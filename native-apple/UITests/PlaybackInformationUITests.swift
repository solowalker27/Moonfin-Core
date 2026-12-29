import CoreGraphics
import Vision
import XCTest


private enum AlternateAACCaptionIntent: String {
    case off, embedded, subrip
}

@MainActor
private func verifyAlternateAACVisibleText(_ cue: String?, decoys: [String]) async throws -> XCUIScreenshot {
    let deadline = ContinuousClock.now + .seconds(8)
    repeat {
        let screenshot = XCUIScreen.main.screenshot()
        let recognition = VNRecognizeTextRequest()
        try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
        let visible = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        func seesPhrase(_ phrase: String) -> Bool {
            let escaped = NSRegularExpression.escapedPattern(for: phrase)
            return visible.range(of: "\\b" + escaped + "\\b", options: [.caseInsensitive, .regularExpression]) != nil
        }
        if cue.map(seesPhrase) != false {
            XCTAssertFalse(decoys.contains(where: seesPhrase), "A competing edition's cue must stay hidden. Visible text: \(visible)")
            return screenshot
        }
        try await Task.sleep(for: .milliseconds(200))
    } while ContinuousClock.now < deadline
    XCTFail("The exact chosen alternate edition's authored cue must be visible.")
    return XCUIScreen.main.screenshot()
}

#if os(iOS)
import AVKit
import UIKit

final class PlaybackInformationUITests: XCTestCase {
    private struct TouchChrome {
        let close: CGRect
        let transport: CGRect
        let info: CGRect

        var frames: [CGRect] { [close, transport, info] }
    }

    private struct TransportReport: Decodable {
        let event: String
        let item: String
        let authorized: Bool
        let status: Int
        let position: Int64?
        let source: String?
        let session: String?
        let paused: Bool?
        let method: String?
    }

    private struct TransportReceipt: Decodable {
        let transport: [TransportReport]
    }

    private struct SearchPlaybackReceipt: Decodable {
        struct Detail: Decodable, Equatable {
            let item: String
            let authorized: Bool
            let status: Int
            let beforeNegotiation: Bool
        }

        let details: [Detail]
        let transport: [TransportReport]
        let wrongViewer: Int
    }

    // Translates Search's context action and the Series/episode distinction in item_detail_screen.dart.
    @MainActor
    func testStockJellyfinIPhoneSearchSeriesAndEpisodesPlayTheExactAuthorizedChild() async throws {
        struct Stock: Decodable {
            struct Episode: Decodable {
                let item: String
                let source: String
                let title: String
            }
            let freshSeries: String
            let nextSeries: String
            let leafSeries: String
            let decoys: [String]
            let fresh: Episode
            let next: Episode
            let bookmarked: Episode
            let cold: Episode
        }
        struct Receipt: Decodable {
            struct SeriesRead: Decodable, Equatable {
                let event: String
                let series: String
                let authorized: Bool
                let status: Int
            }
            let details: [SearchPlaybackReceipt.Detail]
            let transport: [TransportReport]
            let seriesReads: [SeriesRead]
            let wrongViewer: Int
        }
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_SEARCH_TV_TITLE_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_SEARCH_TV_TITLE_KEY"],
              let username = fixture["MOONFIN_SEARCH_TV_TITLE_USER"], let password = fixture["MOONFIN_SEARCH_TV_TITLE_PASSWORD"],
              let raw = fixture["MOONFIN_SEARCH_TV_TITLE_STOCK"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Search TV-title fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES", "-applyEDL", "NO", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockTab("Search", in: app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
        search.tap()
        let term = "Cobalt"
        search.typeText(term)
        let keyboardSearch = app.keyboards.buttons["Search"].firstMatch
        if keyboardSearch.isHittable { keyboardSearch.tap() }
        let picker = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        let details = app.navigationBars["Details"]
        func result(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }

        func selectCategory(_ label: String) {
            XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
            picker.tap()
            let option = app.buttons[label].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 6), app.debugDescription)
            option.tap()
            XCTAssertEqual(picker.value as? String, label)
        }

        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func report(_ event: String, item: String, after count: Int) async throws -> TransportReport {
            let deadline = ContinuousClock.now + .seconds(12)
            repeat {
                if let hit = try await receipt().transport.dropFirst(count).first(where: {
                    $0.event == event && $0.item == item
                }) { return hit }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as TransportReport?, "Stock Jellyfin should report \(event) for the exact Episode.")
        }

        func showAction(_ label: String, resultID: String) -> XCUIElement {
            let card = result(resultID)
            XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(card.isHittable, app.debugDescription)
            card.press(forDuration: 0.9)
            let action = app.buttons["catalog.search.tv-title.play." + resultID].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(action.label, label)
            XCTAssertFalse(details.exists)
            return action
        }

        let shows = "TV Shows"
        let episodes = "Episodes"
        selectCategory(shows)
        XCTAssertFalse(result(stock.bookmarked.item).exists)
        let initial = try await receipt()
        let menu = showAction("Resume", resultID: stock.nextSeries)
        let entered = try await receipt()
        XCTAssertEqual(entered.details, initial.details)
        XCTAssertEqual(entered.seriesReads, initial.seriesReads)
        XCTAssertTrue(entered.transport.isEmpty)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.15)).tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 5), app.debugDescription)
        let dismissed = try await receipt()
        XCTAssertEqual(dismissed.details, initial.details)
        XCTAssertEqual(dismissed.seriesReads, initial.seriesReads)
        XCTAssertTrue(dismissed.transport.isEmpty)

        func play(_ label: String, resultID: String, episode: Stock.Episode, series: String, position: Int64,
                  category: String, checksNextUp: Bool = false) async throws -> String {
            let before = try await receipt()
            let action = showAction(label, resultID: resultID)
            if checksNextUp || resultID == stock.bookmarked.item {
                attach(app.screenshot(), named: checksNextUp ? "Series Resume in Search" : "Episode Resume in Search")
            }
            action.tap()
            let moving = try waitForInitialChrome(in: app)
            tap(moving.transport, in: app)
            let paused = try waitForChrome(in: app, paused: true)
            let start = try await report("start", item: episode.item, after: before.transport.count)
            XCTAssertEqual(start.position, position)
            XCTAssertEqual(start.source, episode.source)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertTrue(start.authorized)
            XCTAssertEqual(start.status, 204)
            let session = try XCTUnwrap(start.session)
            let scoped = try await receipt()
            let reads = scoped.details.dropFirst(before.details.count)
            XCTAssertTrue(reads.contains { $0.item == resultID && $0.beforeNegotiation && $0.authorized && $0.status == 200 })
            XCTAssertTrue(reads.contains { $0.item == episode.item && $0.beforeNegotiation && $0.authorized && $0.status == 200 })
            XCTAssertTrue(reads.allSatisfy { $0.authorized && $0.status == 200 && [resultID, episode.item, series].contains($0.item) },
                          "The native episode queue may read its exact parent Series, but no other title.")
            let seriesReads = scoped.seriesReads.dropFirst(before.seriesReads.count)
            if resultID != episode.item {
                XCTAssertTrue(seriesReads.contains { $0.event == "episodes" && $0.series == series && $0.authorized && $0.status == 200 })
            }
            XCTAssertTrue(seriesReads.allSatisfy { $0.series == series && $0.authorized && $0.status == 200 })
            XCTAssertEqual(seriesReads.contains { $0.event == "nextUp" }, checksNextUp)
            tap(paused.close, in: app)
            XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8), app.debugDescription)
            let stop = try await report("stop", item: episode.item, after: before.transport.count)
            XCTAssertEqual(stop.source, episode.source)
            XCTAssertEqual(stop.session, session)
            XCTAssertTrue(stop.authorized)
            XCTAssertEqual(stop.status, 204)
            XCTAssertFalse(details.exists)
            XCTAssertTrue(result(resultID).waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(picker.value as? String, category)
            XCTAssertEqual(search.value as? String, term)
            return session
        }

        let fresh = try await play("Play", resultID: stock.freshSeries, episode: stock.fresh, series: stock.freshSeries,
                                   position: 0, category: shows)
        let next = try await play("Resume", resultID: stock.nextSeries, episode: stock.next, series: stock.nextSeries,
                                  position: 180_000_000, category: shows, checksNextUp: true)
        XCTAssertFalse(result(stock.bookmarked.item).exists)
        let beforeDetails = try await receipt()
        result(stock.nextSeries).tap()
        XCTAssertTrue(details.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 6), app.debugDescription)
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(result(stock.nextSeries).waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(picker.value as? String, shows)
        XCTAssertEqual(search.value as? String, term)
        let afterDetails = try await receipt()
        XCTAssertEqual(afterDetails.transport.count, beforeDetails.transport.count, "Plain tap opens Details without playback.")

        selectCategory(episodes)
        XCTAssertFalse(result(stock.nextSeries).exists)
        let marked = try await play("Resume", resultID: stock.bookmarked.item, episode: stock.bookmarked, series: stock.leafSeries,
                                    position: 230_000_000, category: episodes)
        let cold = try await play("Play", resultID: stock.cold.item, episode: stock.cold, series: stock.leafSeries,
                                  position: 0, category: episodes)
        let final = try await receipt()
        XCTAssertEqual(final.transport.filter { $0.event == "start" }.compactMap(\.session), [fresh, next, marked, cold])
        XCTAssertEqual(final.transport.filter { $0.event == "stop" }.compactMap(\.session), [fresh, next, marked, cold])
        XCTAssertEqual(final.transport.filter { $0.event == "negotiate" }.map(\.item),
                       [stock.fresh.item, stock.next.item, stock.bookmarked.item, stock.cold.item])
        XCTAssertTrue(final.transport.allSatisfy { $0.authorized && !stock.decoys.contains($0.item) })
        XCTAssertEqual(final.wrongViewer, 0)
    }

    // Translates the pinned watched and favorite actions for the exact local Series in Search.
    @MainActor
    func testStockJellyfinIPhoneSearchSeriesActionsUseOneContainerMutationAndFreshEpisodes() async throws {
        struct Receipt: Decodable {
            struct Write: Decodable {
                let item: String
                let endpoint: String
                let method: String
                let authorized: Bool
                let status: Int
            }

            struct SeriesRead: Decodable {
                let event: String
                let series: String
                let authorized: Bool
                let status: Int
            }

            let details: [SearchPlaybackReceipt.Detail]
            let seriesReads: [SeriesRead]
            let transport: [TransportReport]
            let writes: [Write]
            let heldSeriesDetails: Int
            let wrongViewer: Int
        }

        let fixture = ProcessInfo.processInfo.environment
        guard fixture["MOONFIN_SEARCH_TV_TITLE_MODE"] == "series-actions",
              let address = fixture["MOONFIN_SEARCH_TV_TITLE_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_SEARCH_TV_TITLE_KEY"], let username = fixture["MOONFIN_SEARCH_TV_TITLE_USER"],
              let password = fixture["MOONFIN_SEARCH_TV_TITLE_PASSWORD"],
              let target = fixture["MOONFIN_SEARCH_SERIES_TARGET"], let adjacent = fixture["MOONFIN_SEARCH_SERIES_ADJACENT"] else {
            throw XCTSkip("Run the stock Jellyfin iPhone Search Series actions fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "YES"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockTab("Search", in: app)

        let query = "Cobalt"
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
        search.tap()
        search.typeText(query)
        let keyboardSearch = app.keyboards.buttons["Search"].firstMatch
        if keyboardSearch.isHittable { keyboardSearch.tap() }
        let picker = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
        picker.tap()
        let shows = app.buttons["TV Shows"].firstMatch
        XCTAssertTrue(shows.waitForExistence(timeout: 6), app.debugDescription)
        shows.tap()
        XCTAssertEqual(picker.value as? String, "TV Shows")

        func result(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func action(_ name: String, at id: String) -> XCUIElement {
            app.buttons["catalog.search.series." + name + "." + id].firstMatch
        }
        func playback(at id: String) -> XCUIElement {
            app.buttons["catalog.search.tv-title.play." + id].firstMatch
        }
        func control(_ path: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(_ matches: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            repeat {
                let receipt = try await control("state")
                if matches(receipt) { return receipt }
                try await Task.sleep(for: .milliseconds(100))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Receipt?, "Expected the exact Series and child readback from stock Jellyfin.")
        }

        func openMenu(_ id: String, play: String, favorite: String, watched: String) {
            let series = result(id)
            XCTAssertTrue(series.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(series.isHittable, app.debugDescription)
            series.press(forDuration: 0.9)
            let playAction = playback(at: id)
            XCTAssertTrue(playAction.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(playAction.label, play)
            XCTAssertEqual(action("favorite", at: id).label, favorite)
            XCTAssertEqual(action("watched", at: id).label, watched)
        }
        func cancelMenu(_ id: String) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.15)).tap()
            XCTAssertTrue(playback(at: id).waitForNonExistence(timeout: 6), app.debugDescription)
        }

        let addFavorite = "Add to Favorites"
        let removeFavorite = "Remove from Favorites"
        let watch = "Mark Watched"
        let unwatch = "Mark Unwatched"
        let initial = try await control("state")
        openMenu(adjacent, play: "Play", favorite: removeFavorite, watched: watch)
        XCTAssertFalse(action("favorite", at: target).exists)
        cancelMenu(adjacent)
        let cancelled = try await control("state")
        XCTAssertEqual(cancelled.details, initial.details)
        XCTAssertTrue(cancelled.writes.isEmpty && cancelled.transport.isEmpty)

        func change(_ name: String, play: String, favorite: String, watched: String, writes: Int, watchedChanges: Int) async throws -> Receipt {
            openMenu(target, play: play, favorite: favorite, watched: watched)
            action(name, at: target).tap()
            return try await waitForReceipt {
                $0.writes.count == writes && $0.details.count >= initial.details.count + writes * 2
                    && $0.seriesReads.count >= initial.seriesReads.count + watchedChanges * 2
            }
        }

        _ = try await change("favorite", play: "Resume", favorite: addFavorite, watched: watch, writes: 1, watchedChanges: 0)
        _ = try await change("watched", play: "Resume", favorite: removeFavorite, watched: watch, writes: 2, watchedChanges: 1)
        _ = try await change("favorite", play: "Play", favorite: removeFavorite, watched: unwatch, writes: 3, watchedChanges: 1)
        let changed = try await change("watched", play: "Play", favorite: addFavorite, watched: unwatch, writes: 4, watchedChanges: 2)
        XCTAssertEqual(changed.writes.map(\.method), ["POST", "POST", "DELETE", "DELETE"])
        XCTAssertEqual(changed.writes.map(\.endpoint), [
            "/UserFavoriteItems", "/UserPlayedItems", "/UserFavoriteItems", "/UserPlayedItems",
        ])
        XCTAssertTrue(changed.writes.allSatisfy { $0.item == target && $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(changed.details.dropFirst(initial.details.count).allSatisfy {
            $0.item == target && $0.authorized && $0.status == 200
        })
        let childReads = changed.seriesReads.dropFirst(initial.seriesReads.count)
        XCTAssertEqual(childReads.count, 4)
        XCTAssertTrue(childReads.allSatisfy { $0.event == "episodes" && $0.series == target && $0.authorized && $0.status == 200 })

        openMenu(target, play: "Play", favorite: addFavorite, watched: watch)
        attach(app.screenshot(), named: "Series Search actions after stock completion changes")
        cancelMenu(target)
        XCTAssertEqual(picker.value as? String, "TV Shows")
        XCTAssertEqual(search.value as? String, query)

        openMenu(adjacent, play: "Play", favorite: removeFavorite, watched: watch)
        _ = try await control("hold-series-detail", method: "POST")
        action("watched", at: adjacent).tap()
        _ = try await waitForReceipt { $0.heldSeriesDetails == 1 }
        search.tap()
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: query.count) + "Relay")
        if keyboardSearch.isHittable { keyboardSearch.tap() }
        XCTAssertTrue(result(adjacent).waitForNonExistence(timeout: 8), app.debugDescription)
        _ = try await control("release", method: "POST")
        _ = try await waitForReceipt { $0.details.last?.item == adjacent }
        XCTAssertTrue(result(target).waitForExistence(timeout: 8), app.debugDescription)

        result(target).tap()
        let details = app.navigationBars["Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Cobalt Relay"].exists)
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(result(target).waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(search.value as? String, "Relay")
        let final = try await control("state")
        XCTAssertEqual(final.writes.count, 4)
        XCTAssertEqual(final.wrongViewer, 0)
        XCTAssertTrue(final.transport.isEmpty)
    }

    // Translates the pinned Episode watched, favorite, and Go to Series actions in the Search result menu.
    @MainActor
    func testStockJellyfinIPhoneSearchEpisodeActionsUseOnlyTheExactEpisodeAndParent() async throws {
        struct Receipt: Decodable {
            struct Write: Decodable {
                let item: String
                let endpoint: String
                let method: String
                let authorized: Bool
                let status: Int
            }

            let details: [SearchPlaybackReceipt.Detail]
            let transport: [TransportReport]
            let writes: [Write]
            let heldEpisodeDetails: Int
            let wrongViewer: Int
        }

        let fixture = ProcessInfo.processInfo.environment
        guard fixture["MOONFIN_SEARCH_TV_TITLE_MODE"] == "episode-actions",
              let address = fixture["MOONFIN_SEARCH_TV_TITLE_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_SEARCH_TV_TITLE_KEY"], let username = fixture["MOONFIN_SEARCH_TV_TITLE_USER"],
              let password = fixture["MOONFIN_SEARCH_TV_TITLE_PASSWORD"],
              let target = fixture["MOONFIN_SEARCH_EPISODE_TARGET"], let sibling = fixture["MOONFIN_SEARCH_EPISODE_SIBLING"],
              let parent = fixture["MOONFIN_SEARCH_EPISODE_PARENT"], let unrelatedSeries = fixture["MOONFIN_SEARCH_EPISODE_UNRELATED_SERIES"] else {
            throw XCTSkip("Run the stock Jellyfin iPhone Search Episode actions fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockTab("Search", in: app)

        let term = "Cobalt"
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
        search.tap()
        search.typeText(term)
        let keyboardSearch = app.keyboards.buttons["Search"].firstMatch
        if keyboardSearch.isHittable { keyboardSearch.tap() }
        let picker = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        let episodes = "Episodes"
        let shows = "TV Shows"
        func selectCategory(_ title: String) {
            XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
            picker.tap()
            let option = app.buttons[title].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 6), app.debugDescription)
            option.tap()
            XCTAssertEqual(picker.value as? String, title)
        }
        func result(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func action(_ name: String, at id: String) -> XCUIElement {
            app.buttons["catalog.search.episode." + name + "." + id].firstMatch
        }
        func playback(at id: String) -> XCUIElement {
            app.buttons["catalog.search.tv-title.play." + id].firstMatch
        }

        func control(_ path: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func waitForReceipt(_ matches: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(10)
            repeat {
                let receipt = try await control("state")
                if matches(receipt) { return receipt }
                try await Task.sleep(for: .milliseconds(100))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Receipt?, "Expected the exact stock Jellyfin Episode operation.")
        }

        func openMenu(_ id: String, play: String, favorite: String, watched: String) {
            let episode = result(id)
            XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(episode.isHittable, app.debugDescription)
            episode.press(forDuration: 0.9)
            let playAction = playback(at: id)
            XCTAssertTrue(playAction.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(playAction.label, play)
            XCTAssertEqual(action("favorite", at: id).label, favorite)
            XCTAssertEqual(action("watched", at: id).label, watched)
            XCTAssertEqual(action("series", at: id).label, "Go to Series")
        }

        func cancelMenu(_ id: String) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.15)).tap()
            XCTAssertTrue(playback(at: id).waitForNonExistence(timeout: 6), app.debugDescription)
        }

        let addFavorite = "Add to Favorites"
        let removeFavorite = "Remove from Favorites"
        let watch = "Mark Watched"
        let unwatch = "Mark Unwatched"
        selectCategory(shows)
        XCTAssertTrue(result(unrelatedSeries).waitForExistence(timeout: 8), app.debugDescription)
        result(unrelatedSeries).press(forDuration: 0.9)
        XCTAssertTrue(playback(at: unrelatedSeries).waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(action("favorite", at: unrelatedSeries).exists || action("series", at: unrelatedSeries).exists)
        cancelMenu(unrelatedSeries)
        selectCategory(episodes)

        let initial = try await control("state")
        openMenu(sibling, play: "Resume", favorite: removeFavorite, watched: watch)
        XCTAssertFalse(action("favorite", at: target).exists)
        cancelMenu(sibling)
        let cancelled = try await control("state")
        XCTAssertEqual(cancelled.details, initial.details)
        XCTAssertTrue(cancelled.writes.isEmpty && cancelled.transport.isEmpty)

        func change(_ name: String, favorite: String, watched: String, count: Int) async throws -> Receipt {
            openMenu(target, play: "Play", favorite: favorite, watched: watched)
            action(name, at: target).tap()
            return try await waitForReceipt {
                $0.writes.count == count && $0.details.count >= initial.details.count + count * 2
            }
        }

        _ = try await change("favorite", favorite: addFavorite, watched: watch, count: 1)
        _ = try await change("watched", favorite: removeFavorite, watched: watch, count: 2)
        _ = try await change("favorite", favorite: removeFavorite, watched: unwatch, count: 3)
        let changed = try await change("watched", favorite: addFavorite, watched: unwatch, count: 4)
        XCTAssertEqual(changed.writes.map(\.method), ["POST", "POST", "DELETE", "DELETE"])
        XCTAssertEqual(changed.writes.map(\.endpoint), [
            "/UserFavoriteItems", "/UserPlayedItems", "/UserFavoriteItems", "/UserPlayedItems",
        ])
        XCTAssertTrue(changed.writes.allSatisfy { $0.item == target && $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(changed.details.dropFirst(initial.details.count).allSatisfy {
            $0.item == target && $0.authorized && $0.status == 200
        })

        let details = app.navigationBars["Details"]
        openMenu(target, play: "Play", favorite: addFavorite, watched: watch)
        attach(app.screenshot(), named: "Local Jellyfin Episode actions in native Search")
        action("series", at: target).tap()
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Distant Watch"].exists)
        let series = try await waitForReceipt {
            $0.details.dropFirst(changed.details.count).contains { $0.item == parent }
        }
        let parentReads = series.details.dropFirst(changed.details.count)
        XCTAssertEqual(parentReads.first?.item, target)
        XCTAssertTrue(parentReads.allSatisfy { [target, parent].contains($0.item) && $0.authorized && $0.status == 200 })
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(result(target).waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(search.value as? String, term)
        XCTAssertEqual(picker.value as? String, episodes)

        openMenu(sibling, play: "Resume", favorite: removeFavorite, watched: watch)
        _ = try await control("hold-episode-detail", method: "POST")
        action("watched", at: sibling).tap()
        _ = try await waitForReceipt { $0.heldEpisodeDetails == 1 }
        search.tap()
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: term.count) + "Cold")
        if keyboardSearch.isHittable { keyboardSearch.tap() }
        XCTAssertTrue(result(sibling).waitForNonExistence(timeout: 8), app.debugDescription)
        _ = try await control("release", method: "POST")
        _ = try await waitForReceipt { $0.details.last?.item == sibling }
        XCTAssertTrue(result(target).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(search.value as? String, "Cold")

        result(target).tap()
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Cobalt Cold"].exists)
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(result(target).waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(search.value as? String, "Cold")
        let final = try await control("state")
        XCTAssertEqual(final.writes.count, 4)
        XCTAssertEqual(final.wrongViewer, 0)
        XCTAssertTrue(final.transport.isEmpty)
    }

    // The pinned Series card supplies context actions in the standard Library grid, list and grouped view.
    @MainActor
    func testStockJellyfinIPhoneLibrarySeriesContextActionsAndPrivatePlaylist() async throws {
        struct Stock: Decodable {
            struct Episode: Decodable { let item: String; let source: String }
            let library: String
            let target: String
            let neighbor: String
            let playlist: String
            let stale: String
            let `public`: String
            let peer: String
            let expectedEpisodes: [String]
            let blocked: String
            let resume: Episode
            let fresh: Episode
        }
        struct Receipt: Decodable {
            struct Write: Decodable {
                let item: String
                let authorized: Bool
                let status: Int
            }
            struct Mutation: Decodable {
                let item: String
                let endpoint: String
                let method: String
                let status: Int
                let authorized: Bool
            }
            struct Read: Decodable {
                let kind: String
                let offset: Int
                let limit: Int
                let authorized: Bool
                let status: Int
                let afterWrite: Bool
            }
            struct SeriesRead: Decodable, Equatable {
                let event: String
                let series: String
                let authorized: Bool
                let status: Int
            }
            let details: [SearchPlaybackReceipt.Detail]
            let seriesReads: [SeriesRead]
            let reads: [Read]
            let writes: [Write]
            let mutations: [Mutation]
            let transport: [TransportReport]
            let unexpectedWrites: [String]
            let madeStalePublic: Bool
            let rejectedReadback: Bool
        }
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_IPHONE_LIBRARY_SERIES_ACTIONS_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let username = environment[prefix + "USER"], let password = environment[prefix + "PASSWORD"],
              let key = environment[prefix + "KEY"], let raw = environment[prefix + "STOCK"] else {
            throw XCTSkip("Run with the disposable stock iPhone Series Library actions fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        XCTAssertEqual(stock.expectedEpisodes.count, 67)
        XCTAssertFalse(stock.expectedEpisodes.contains(stock.blocked))
        func receipt(_ route: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            if method == "POST" { return try await receipt() }
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitFor(_ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var value = try await receipt()
            while !predicate(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                value = try await receipt()
            }
            XCTAssertTrue(predicate(value), "The exact stock Jellyfin request should be observed.")
            return value
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES", "-applyEDL", "NO", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockTab("Libraries", in: app)
        let link = app.buttons["catalog.library." + stock.library].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 8), app.debugDescription)
        link.tap()
        let browse = app.navigationBars["Series Playlist Archive"]
        let details = app.navigationBars["Details"]
        XCTAssertTrue(browse.waitForExistence(timeout: 8), app.debugDescription)
        let target = app.buttons["catalog.item." + stock.target].firstMatch
        let neighbor = app.buttons["catalog.item." + stock.neighbor].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 8) && neighbor.exists, app.debugDescription)
        let gridHeight = neighbor.frame.height
        func action(_ name: String, _ item: String) -> XCUIElement {
            app.buttons["catalog.library.series.\(name).\(item)"].firstMatch
        }
        func openMenu(_ card: XCUIElement, item: String, play: String? = nil) {
            XCTAssertTrue(card.isHittable, app.debugDescription)
            card.press(forDuration: 0.9)
            let playback = action("play", item)
            XCTAssertTrue(playback.waitForExistence(timeout: 6), app.debugDescription)
            if let play { XCTAssertEqual(playback.label, play) }
            XCTAssertFalse(details.exists)
        }
        func cancelMenu(_ item: String) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.15)).tap()
            XCTAssertTrue(action("play", item).waitForNonExistence(timeout: 6), app.debugDescription)
        }
        let initial = try await receipt()
        openMenu(target, item: stock.target, play: "Resume")
        XCTAssertEqual(action("playlist", stock.target).label, "Add to Playlist")
        XCTAssertFalse(action("play", stock.neighbor).exists)
        cancelMenu(stock.target)
        let dismissed = try await receipt()
        XCTAssertEqual(dismissed.details, initial.details)
        XCTAssertEqual(dismissed.seriesReads, initial.seriesReads)
        XCTAssertTrue(dismissed.transport.isEmpty && dismissed.writes.isEmpty && dismissed.mutations.isEmpty)

        func play(_ card: XCUIElement, series: String, label: String, episode: Stock.Episode, position: Int64,
                  expectsNext: Bool) async throws -> String {
            let before = try await receipt()
            openMenu(card, item: series, play: label)
            action("play", series).tap()
            let started = try await waitFor { $0.transport.dropFirst(before.transport.count).contains { $0.event == "start" } }
            let start = try XCTUnwrap(started.transport.dropFirst(before.transport.count).first { $0.event == "start" })
            XCTAssertEqual(start.item, episode.item)
            XCTAssertEqual(start.position, position)
            XCTAssertEqual(start.source, episode.source)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertTrue(start.authorized && start.status == 204)
            for id in [series, episode.item] {
                XCTAssertTrue(started.details.dropFirst(before.details.count).contains {
                    $0.item == id && $0.authorized && $0.status == 200 && $0.beforeNegotiation
                })
            }
            let requests = started.seriesReads.dropFirst(before.seriesReads.count)
            XCTAssertTrue(requests.allSatisfy { $0.series == series && $0.authorized && $0.status == 200 })
            XCTAssertTrue(requests.contains { $0.event == "episodes" })
            XCTAssertEqual(requests.contains { $0.event == "nextUp" }, expectsNext)
            let session = try XCTUnwrap(start.session)
            func visibleCloseFrame() -> CGRect? {
                guard let snapshot = try? app.snapshot() else { return nil }
                var pending: [any XCUIElementSnapshot] = [snapshot]
                while let element = pending.popLast() {
                    if ["playback-close", "Close Button"].contains(element.identifier),
                       snapshot.frame.contains(element.frame), app.showsPlaybackControl(in: element.frame) {
                        return element.frame
                    }
                    pending.append(contentsOf: element.children)
                }
                return nil
            }
            let revealPoints = [CGVector(dx: 0.27, dy: 0.60), CGVector(dx: 0.50, dy: 0.51), CGVector(dx: 0.64, dy: 0.55)]
            var closeFrame = visibleCloseFrame()
            for point in revealPoints where closeFrame == nil {
                app.coordinate(withNormalizedOffset: point).tap()
                try await Task.sleep(for: .milliseconds(350))
                closeFrame = visibleCloseFrame()
            }
            tap(try XCTUnwrap(closeFrame, app.debugDescription), in: app)
            let ended = try await waitFor { $0.transport.contains { $0.event == "stop" && $0.session == session } }
            let stop = try XCTUnwrap(ended.transport.first { $0.event == "stop" && $0.session == session })
            XCTAssertEqual(stop.item, episode.item)
            XCTAssertEqual(stop.source, episode.source)
            XCTAssertTrue(stop.authorized && stop.status == 204)
            XCTAssertTrue(card.waitForExistence(timeout: 6) && card.isHittable && browse.exists, app.debugDescription)
            XCTAssertFalse(details.exists)
            return session
        }
        let resumed = try await play(target, series: stock.target, label: "Resume", episode: stock.resume,
                                     position: 180_000_000, expectsNext: true)
        let options = app.buttons["catalog.view-options"].firstMatch
        XCTAssertTrue(options.isHittable, app.debugDescription)
        options.tap()
        let list = app.buttons["List"].firstMatch
        if !list.exists { app.buttons["View As"].firstMatch.tap() }
        XCTAssertTrue(list.waitForExistence(timeout: 6), app.debugDescription)
        list.tap()
        XCTAssertLessThan(neighbor.frame.height, gridHeight)

        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
        search.tap()
        search.typeText("Neighbor")
        let keyboardSearch = app.keyboards.buttons["Search"].firstMatch
        if keyboardSearch.isHittable { keyboardSearch.tap() }
        XCTAssertTrue(neighbor.waitForExistence(timeout: 8) && target.waitForNonExistence(timeout: 6), app.debugDescription)
        func mutate(_ name: String, _ label: String, endpoint: String, method: String, count: Int) async throws {
            let before = try await receipt()
            openMenu(neighbor, item: stock.neighbor)
            let mutation = action(name, stock.neighbor)
            XCTAssertEqual(mutation.label, label)
            mutation.tap()
            let result = try await waitFor { $0.mutations.count == count && $0.details.count >= before.details.count + 2 }
            let write = try XCTUnwrap(result.mutations.last)
            XCTAssertEqual(write.item, stock.neighbor)
            XCTAssertEqual(write.endpoint, endpoint)
            XCTAssertEqual(write.method, method)
            XCTAssertTrue(write.authorized && (200..<300).contains(write.status))
            XCTAssertEqual(result.transport.count, before.transport.count)
            XCTAssertTrue(neighbor.isHittable, app.debugDescription)
        }
        try await mutate("favorite", "Add to Favorites", endpoint: "/UserFavoriteItems", method: "POST", count: 1)
        try await mutate("watched", "Mark Watched", endpoint: "/UserPlayedItems", method: "POST", count: 2)
        try await mutate("favorite", "Remove from Favorites", endpoint: "/UserFavoriteItems", method: "DELETE", count: 3)
        try await mutate("watched", "Mark Unwatched", endpoint: "/UserPlayedItems", method: "DELETE", count: 4)
        let fresh = try await play(neighbor, series: stock.neighbor, label: "Play", episode: stock.fresh, position: 0, expectsNext: false)
        XCTAssertNotEqual(resumed, fresh)
        XCTAssertEqual(search.value as? String, "Neighbor")
        let searchClose = app.buttons["Close"].firstMatch
        let searchCancel = app.buttons["Cancel"].firstMatch
        if !searchClose.exists && !searchCancel.exists { search.tap() }
        let endSearch = searchClose.exists ? searchClose : searchCancel
        XCTAssertTrue(endSearch.waitForExistence(timeout: 6), app.debugDescription)
        endSearch.tap()
        XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)

        options.tap()
        let group = app.buttons["catalog.library.group"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 8), app.debugDescription)
        group.tap()
        app.buttons["Genres"].firstMatch.tap()
        let category = app.buttons["catalog.library.category"].firstMatch
        XCTAssertTrue(category.waitForExistence(timeout: 8), app.debugDescription)
        category.tap()
        app.buttons["Drama"].firstMatch.tap()
        let grouped = app.buttons["catalog.library.genre.Drama.item." + stock.target].firstMatch
        XCTAssertTrue(grouped.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["catalog.library.genre.Action.item." + stock.target].exists)
        XCTAssertEqual(category.label, "Drama")

        let picker = app.navigationBars["Add to Playlist"]
        let selected = app.buttons["library-list.item." + stock.playlist].firstMatch
        let stale = app.buttons["library-list.item." + stock.stale].firstMatch
        func openPicker() {
            openMenu(grouped, item: stock.target)
            action("playlist", stock.target).tap()
            XCTAssertTrue(picker.waitForExistence(timeout: 8) && selected.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(stale.exists)
            XCTAssertFalse(app.buttons["library-list.item." + stock.public].exists)
            XCTAssertFalse(app.buttons["library-list.item." + stock.peer].exists)
        }
        openPicker()
        picker.buttons["Cancel"].tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(category.label, "Drama")
        let cancelled = try await receipt()
        XCTAssertTrue(cancelled.reads.isEmpty && cancelled.writes.isEmpty)
        openPicker()
        let staleState = try await receipt("unprivate", method: "POST")
        XCTAssertTrue(staleState.madeStalePublic)
        stale.tap()
        XCTAssertTrue(app.staticTexts["This account doesn’t have permission for that action."].waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await receipt()
        XCTAssertTrue(refused.reads.isEmpty && refused.writes.isEmpty)
        selected.tap()
        let verify = app.buttons["library-list.verify-series"].firstMatch
        XCTAssertTrue(verify.waitForExistence(timeout: 10), app.debugDescription)
        let accepted = try await receipt()
        XCTAssertTrue(accepted.rejectedReadback && picker.exists)
        XCTAssertEqual(accepted.writes.count, 1)
        XCTAssertEqual(accepted.writes.first?.item, stock.target)
        XCTAssertEqual(accepted.writes.first?.status, 204)
        XCTAssertTrue(accepted.writes.first?.authorized == true)
        XCTAssertEqual(accepted.reads.map(\.offset), [0, 60, 0, 60])
        verify.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(category.label, "Drama")
        XCTAssertTrue(grouped.isHittable, app.debugDescription)
        let saved = try await receipt()
        XCTAssertEqual(saved.writes.count, 1)
        XCTAssertEqual(saved.reads.filter(\.afterWrite).map(\.offset), [0, 60, 120])

        grouped.tap()
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Quill Expansion"].exists)
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(browse.waitForExistence(timeout: 6) && grouped.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(category.label, "Drama")
        XCTAssertFalse(app.buttons["catalog.library.genre.Action.item." + stock.target].exists)
        let final = try await receipt()
        XCTAssertEqual(final.transport.filter { $0.event == "start" }.map(\.session), [resumed, fresh])
        XCTAssertEqual(final.transport.filter { $0.event == "stop" }.map(\.session), [resumed, fresh])
        XCTAssertEqual(final.mutations.count, 4)
        XCTAssertTrue(final.unexpectedWrites.isEmpty)
        XCTAssertEqual(final.writes.count, 1)
    }

    // The pinned Library grid and list send their exact long-pressed Movie into context_action.dart.
    @MainActor
    func testStockJellyfinIPhoneLibraryMovieContextActionsInGridAndList() async throws {
        struct Receipt: Decodable {
            struct PlaylistWrite: Decodable {
                let path: String
                let item: String
                let method: String
                let status: Int
                let authorized: Bool
            }
            struct Mutation: Decodable {
                let endpoint: String
                let item: String
                let method: String
                let status: Int
                let authorized: Bool
            }
            struct PlaylistRead: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
            }
            let transport: [TransportReport]
            let details: [SearchPlaybackReceipt.Detail]
            let writes: [PlaylistWrite]
            let mutationWrites: [Mutation]
            let playlistReads: [PlaylistRead]
            let wrongViewer: Int
            let outsidePages: Int
            let serverSearches: Int
        }
        let fixture = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_BROWSE_SEARCH_"
        guard fixture["MOONFIN_IPHONE_LIBRARY_MOVIE_ACTIONS"] == "1",
              let address = fixture[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Movie Library actions fixture.")
        }
        func id(_ key: String) throws -> String { try XCTUnwrap(fixture[prefix + key]) }
        let key = try id("KEY")
        let resume = try id("RESUME")
        let fresh = try id("FRESH")
        let decoy = try id("DECOY")
        let playlist = try id("PLAYLIST")
        let otherLists = try [id("PUBLIC_PLAYLIST"), id("PEER_PLAYLIST")]
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES", "-applyEDL", "NO", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        try signInToStockJellyfin(in: app, address: address, username: id("USER"), password: id("PASSWORD"))
        openStockTab("Libraries", in: app)
        let libraryLink = try app.buttons["catalog.library." + id("OWNED")].firstMatch
        XCTAssertTrue(libraryLink.waitForExistence(timeout: 8), app.debugDescription)
        libraryLink.tap()
        let browse = app.navigationBars["Playback Archive"]
        let details = app.navigationBars["Details"]
        XCTAssertTrue(browse.waitForExistence(timeout: 8), app.debugDescription)
        func card(_ item: String) -> XCUIElement { app.buttons["catalog.item." + item].firstMatch }
        let resumeCard = card(resume)
        let freshCard = card(fresh)
        XCTAssertTrue(resumeCard.waitForExistence(timeout: 8) && freshCard.exists, app.debugDescription)
        XCTAssertFalse(card(decoy).exists)
        let gridHeight = freshCard.frame.height

        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitFor(_ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var current = try await receipt()
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            XCTAssertTrue(predicate(current), "The expected exact Stock Jellyfin operation did not finish.")
            return current
        }
        func action(_ type: String, on item: String) -> XCUIElement {
            app.buttons["catalog.library.movie.\(type).\(item)"].firstMatch
        }
        func openMenu(_ item: String, expecting label: String) {
            XCTAssertTrue(card(item).isHittable, app.debugDescription)
            card(item).press(forDuration: 0.9)
            let play = action("play", on: item)
            XCTAssertTrue(play.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(play.label, label)
            XCTAssertFalse(action("play", on: item == resume ? fresh : resume).exists)
            XCTAssertFalse(details.exists)
        }
        func cancelMenu(_ item: String) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.15)).tap()
            XCTAssertTrue(action("play", on: item).waitForNonExistence(timeout: 5), app.debugDescription)
        }
        let initial = try await receipt()
        openMenu(resume, expecting: "Resume")
        XCTAssertEqual(action("favorite", on: resume).label, "Add to Favorites")
        XCTAssertEqual(action("watched", on: resume).label, "Mark Watched")
        XCTAssertEqual(action("playlist", on: resume).label, "Add to Playlist")
        cancelMenu(resume)
        let dismissed = try await receipt()
        XCTAssertEqual(dismissed.details, initial.details)
        XCTAssertTrue(dismissed.transport.isEmpty && dismissed.writes.isEmpty && dismissed.mutationWrites.isEmpty)

        func mutate(_ type: String, _ label: String, item: String, playTitle: String,
                    method: String, endpoint: String, count: Int) async throws {
            let before = try await receipt()
            openMenu(item, expecting: playTitle)
            let button = action(type, on: item)
            XCTAssertEqual(button.label, label)
            button.tap()
            let result = try await waitFor { report in
                report.mutationWrites.count >= count && report.details.count >= before.details.count + 2
            }
            let write = try XCTUnwrap(result.mutationWrites.last)
            XCTAssertTrue(write.authorized && (200..<300).contains(write.status))
            XCTAssertEqual(write.item, item)
            XCTAssertEqual(write.method, method)
            XCTAssertEqual(write.endpoint, endpoint)
            XCTAssertTrue(result.details.dropFirst(before.details.count).allSatisfy { $0.item == item && $0.authorized && $0.status == 200 })
            XCTAssertEqual(result.transport.count, before.transport.count)
            XCTAssertTrue(card(item).waitForExistence(timeout: 6), app.debugDescription)
        }
        try await mutate("favorite", "Add to Favorites", item: resume, playTitle: "Resume", method: "POST", endpoint: "/UserFavoriteItems", count: 1)
        try await mutate("favorite", "Remove from Favorites", item: resume, playTitle: "Resume", method: "DELETE", endpoint: "/UserFavoriteItems", count: 2)

        let picker = app.navigationBars["Add to Playlist"]
        let destination = app.buttons["library-list.item." + playlist].firstMatch
        func openPlaylistPicker() {
            openMenu(resume, expecting: "Resume")
            action("playlist", on: resume).tap()
            XCTAssertTrue(picker.waitForExistence(timeout: 6) && destination.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(otherLists.allSatisfy { !app.buttons["library-list.item." + $0].exists })
        }
        openPlaylistPicker()
        picker.buttons["Cancel"].tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 6), app.debugDescription)
        let cancelled = try await receipt()
        XCTAssertTrue(cancelled.writes.isEmpty)
        openPlaylistPicker()
        destination.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8), app.debugDescription)
        let saved = try await receipt()
        let playlistWrite = try XCTUnwrap(saved.writes.first)
        XCTAssertEqual(saved.writes.count, 1)
        XCTAssertTrue(playlistWrite.authorized && (200..<300).contains(playlistWrite.status))
        XCTAssertEqual(playlistWrite.item, resume)
        XCTAssertEqual(playlistWrite.method, "POST")
        XCTAssertEqual(playlistWrite.path, "/Playlists/" + playlist + "/Items")
        XCTAssertEqual(saved.playlistReads.filter { $0.path == playlistWrite.path && $0.authorized && $0.status == 200 }.count, 2)

        func play(_ item: String, actionTitle: String, source: String, bookmark: Int64) async throws -> String {
            let before = try await receipt()
            openMenu(item, expecting: actionTitle)
            action("play", on: item).tap()
            let started = try await waitFor { $0.transport.dropFirst(before.transport.count).contains { $0.event == "start" } }
            let start = try XCTUnwrap(started.transport.dropFirst(before.transport.count).first { $0.event == "start" })
            XCTAssertEqual(start.item, item)
            XCTAssertEqual(start.position, bookmark)
            XCTAssertEqual(start.source, source)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertTrue(start.authorized && start.status == 204)
            XCTAssertTrue(started.details.dropFirst(before.details.count).contains {
                $0.item == item && $0.authorized && $0.status == 200 && $0.beforeNegotiation
            })
            let session = try XCTUnwrap(start.session)
            let close = app.playerCloseControl
            func closeIsVisible() -> Bool {
                close.exists && close.isHittable && app.showsPlaybackControl(in: close.frame)
            }
            let revealPoints = [CGVector(dx: 0.27, dy: 0.60), CGVector(dx: 0.50, dy: 0.51), CGVector(dx: 0.64, dy: 0.55)]
            for point in revealPoints where !closeIsVisible() {
                app.coordinate(withNormalizedOffset: point).tap()
                try await Task.sleep(for: .milliseconds(350))
            }
            XCTAssertTrue(closeIsVisible(), app.debugDescription)
            tap(close.frame, in: app)
            XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
            _ = try await waitFor { $0.transport.contains { $0.event == "stop" && $0.session == session && $0.item == item } }
            XCTAssertTrue(card(item).waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertFalse(details.exists)
            return session
        }
        let resumeSession = try await play(resume, actionTitle: "Resume", source: id("RESUME_SOURCE"), bookmark: 180_000_000)

        let options = app.buttons["catalog.view-options"].firstMatch
        XCTAssertTrue(options.isHittable, app.debugDescription)
        options.tap()
        let list = app.buttons["List"].firstMatch
        if !list.exists { app.buttons["View As"].firstMatch.tap() }
        XCTAssertTrue(list.waitForExistence(timeout: 6), app.debugDescription)
        list.tap()
        XCTAssertTrue(freshCard.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertLessThan(freshCard.frame.height, gridHeight)

        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
        search.tap()
        search.typeText("Amber")
        let keyboardSearch = app.keyboards.buttons["Search"].firstMatch
        if keyboardSearch.isHittable { keyboardSearch.tap() }
        XCTAssertTrue(freshCard.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(card(decoy).exists)
        try await mutate("watched", "Mark Watched", item: fresh, playTitle: "Play", method: "POST", endpoint: "/UserPlayedItems", count: 3)
        try await mutate("watched", "Mark Unwatched", item: fresh, playTitle: "Play", method: "DELETE", endpoint: "/UserPlayedItems", count: 4)
        let freshSession = try await play(fresh, actionTitle: "Play", source: id("FRESH_SOURCE"), bookmark: 0)
        XCTAssertEqual(search.value as? String, "Amber")
        XCTAssertNotEqual(resumeSession, freshSession)

        freshCard.tap()
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 6), app.debugDescription)
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(browse.waitForExistence(timeout: 6) && freshCard.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(search.value as? String, "Amber")
        let final = try await receipt()
        XCTAssertEqual(final.transport.filter { $0.event == "start" }.map(\.session), [resumeSession, freshSession])
        XCTAssertEqual(final.transport.filter { $0.event == "stop" }.map(\.session), [resumeSession, freshSession])
        XCTAssertTrue(final.transport.allSatisfy { $0.authorized && $0.item != decoy })
        XCTAssertEqual(final.mutationWrites.count, 4)
        XCTAssertEqual(final.writes.count, 1)
        XCTAssertEqual(final.wrongViewer + final.outsidePages + final.serverSearches, 0)
    }

    // search_screen.dart::_resultItemCard and test/ui/widgets/focus/context_action_play_test.dart
    @MainActor
    func testStockJellyfinIPhoneSearchMovieContextPlaysAndResumesTheExactResult() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard fixture["MOONFIN_IPHONE_SEARCH_MOVIE_CONTEXT"] == "1",
              let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"],
              let username = fixture["MOONFIN_BROWSE_SEARCH_USER"], let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let fresh = fixture["MOONFIN_BROWSE_SEARCH_FRESH"], let freshSource = fixture["MOONFIN_BROWSE_SEARCH_FRESH_SOURCE"],
              let resume = fixture["MOONFIN_BROWSE_SEARCH_RESUME"], let resumeSource = fixture["MOONFIN_BROWSE_SEARCH_RESUME_SOURCE"],
              let decoy = fixture["MOONFIN_BROWSE_SEARCH_DECOY"] else {
            throw XCTSkip("Run the stock Jellyfin iPhone Search Movie context fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES", "-applyEDL", "NO", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockTab("Search", in: app)
        let search = app.searchFields.firstMatch
        let term = "Amber"
        XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
        search.tap()
        search.typeText(term)

        func result(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        let details = app.navigationBars["Details"]
        let keyboardSearch = app.keyboards.buttons["Search"].firstMatch
        if keyboardSearch.isHittable { keyboardSearch.tap() }
        let freshResult = result(fresh)
        let resumeResult = result(resume)
        XCTAssertTrue(freshResult.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(resumeResult.waitForExistence(timeout: 10), app.debugDescription)

        func receipt() async throws -> SearchPlaybackReceipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(SearchPlaybackReceipt.self, from: data)
        }

        func report(_ event: String, item: String, after count: Int) async throws -> TransportReport {
            let deadline = ContinuousClock.now + .seconds(12)
            repeat {
                if let hit = try await receipt().transport.dropFirst(count).first(where: {
                    $0.event == event && $0.item == item
                }) { return hit }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as TransportReport?, "The exact Movie should report \(event) to stock Jellyfin.")
        }

        func showContextAction(_ label: String, for item: String) -> XCUIElement {
            let movie = result(item)
            XCTAssertTrue(movie.isHittable, app.debugDescription)
            movie.press(forDuration: 0.9)
            let action = app.buttons["catalog.search.movie.play." + item].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(action.label, label)
            return action
        }

        let initial = try await receipt()
        let menu = showContextAction("Play", for: fresh)
        attach(app.screenshot(), named: "Search Movie Play context menu")
        let opened = try await receipt()
        XCTAssertEqual(opened.details, initial.details)
        XCTAssertTrue(opened.transport.isEmpty)
        XCTAssertFalse(details.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.15)).tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 5), app.debugDescription)
        let dismissed = try await receipt()
        XCTAssertEqual(dismissed.details, initial.details)
        XCTAssertTrue(dismissed.transport.isEmpty)
        XCTAssertEqual(search.value as? String, term)

        func playMovie(_ item: String, source: String, position: Int64, actionTitle: String) async throws -> String {
            let previous = try await receipt()
            let action = showContextAction(actionTitle, for: item)
            if item == resume { attach(app.screenshot(), named: "Search Movie Resume context menu") }
            action.tap()
            let moving = try waitForInitialChrome(in: app)
            tap(moving.transport, in: app)
            let paused = try waitForChrome(in: app, paused: true)
            let started = try await report("start", item: item, after: previous.transport.count)
            XCTAssertEqual(started.source, source)
            XCTAssertEqual(started.position, position)
            XCTAssertEqual(started.method, "DirectPlay")
            XCTAssertTrue(started.authorized)
            XCTAssertEqual(started.status, 204)
            let session = try XCTUnwrap(started.session)
            let authorized = try await receipt()
            let reads = authorized.details.dropFirst(previous.details.count)
            XCTAssertTrue(reads.contains(where: \.beforeNegotiation), "The exact authorized Details read must precede playback.")
            XCTAssertTrue(reads.allSatisfy { $0.item == item && $0.authorized && $0.status == 200 })
            tap(paused.close, in: app)
            XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 8), app.debugDescription)
            let stopped = try await report("stop", item: item, after: previous.transport.count)
            XCTAssertEqual(stopped.source, source)
            XCTAssertEqual(stopped.session, session)
            XCTAssertEqual(stopped.status, 204)
            XCTAssertTrue(stopped.authorized)
            XCTAssertFalse(details.exists)
            XCTAssertTrue(result(item).waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(search.value as? String, term)
            return session
        }

        let freshSession = try await playMovie(fresh, source: freshSource, position: 0, actionTitle: "Play")
        let resumeSession = try await playMovie(resume, source: resumeSource, position: 180_000_000, actionTitle: "Resume")
        XCTAssertNotEqual(freshSession, resumeSession)
        attach(app.screenshot(), named: "Search query restored after native Close")

        let beforeDetails = try await receipt()
        freshResult.tap()
        XCTAssertTrue(details.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 6), app.debugDescription)
        let back = app.buttons["BackButton"].firstMatch
        XCTAssertTrue(back.isHittable, app.debugDescription)
        back.tap()
        XCTAssertTrue(freshResult.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(search.value as? String, term)
        let final = try await receipt()
        XCTAssertEqual(final.transport.count, beforeDetails.transport.count, "Ordinary Details must not auto-play.")
        XCTAssertEqual(final.transport.filter { $0.event == "start" }.map(\.session), [freshSession, resumeSession])
        XCTAssertEqual(final.transport.filter { $0.event == "stop" }.map(\.session), [freshSession, resumeSession])
        XCTAssertEqual(final.transport.filter { $0.event == "negotiate" }.map(\.item), [fresh, resume])
        XCTAssertTrue(final.transport.allSatisfy { $0.authorized && $0.item != decoy })
        XCTAssertEqual(final.wrongViewer, 0)
    }

    // Translates the watched and favorite actions from context_action.dart for a local Search Movie.
    @MainActor
    func testStockJellyfinIPhoneSearchMovieContextUpdatesOnlyTheAuthorizedViewer() async throws {
        struct Receipt: Decodable {
            struct Write: Decodable {
                let method: String
                let endpoint: String
                let item: String
                let authorized: Bool
                let status: Int
            }

            let details: [SearchPlaybackReceipt.Detail]
            let writes: [Write]
            let transport: [TransportReport]
            let wrongViewer: Int
            let heldDetails: Int
        }

        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_SEARCH_MOVIE_MUTATIONS_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = fixture["MOONFIN_SEARCH_MOVIE_MUTATIONS_KEY"],
              let username = fixture["MOONFIN_SEARCH_MOVIE_MUTATIONS_USER"],
              let password = fixture["MOONFIN_SEARCH_MOVIE_MUTATIONS_PASSWORD"],
              let target = fixture["MOONFIN_SEARCH_MOVIE_MUTATIONS_TARGET"],
              let adjacent = fixture["MOONFIN_SEARCH_MOVIE_MUTATIONS_ADJACENT"] else {
            throw XCTSkip("Run the stock Jellyfin iPhone Search Movie mutation fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockTab("Search", in: app)

        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
        let term = "Amber"
        search.tap()
        search.typeText(term)
        let keyboardSearch = app.keyboards.buttons["Search"].firstMatch
        if keyboardSearch.isHittable { keyboardSearch.tap() }

        func result(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }
        func action(_ name: String, at id: String) -> XCUIElement {
            app.buttons["catalog.search.movie." + name + "." + id].firstMatch
        }
        func openMenu(_ id: String, playLabel: String, favorite: String, watched: String) {
            let movie = result(id)
            XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(movie.isHittable, app.debugDescription)
            movie.press(forDuration: 0.9)
            let play = action("play", at: id)
            XCTAssertTrue(play.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(play.label, playLabel)
            XCTAssertEqual(action("favorite", at: id).label, favorite)
            XCTAssertEqual(action("watched", at: id).label, watched)
            XCTAssertFalse(app.navigationBars["Details"].exists)
        }
        func cancelMenu(_ id: String) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.15)).tap()
            XCTAssertTrue(action("play", at: id).waitForNonExistence(timeout: 5), app.debugDescription)
        }
        func control(_ path: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReceipt(_ matches: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(10)
            repeat {
                let receipt = try await control("state")
                if matches(receipt) { return receipt }
                try await Task.sleep(for: .milliseconds(100))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Receipt?, "Expected the exact stock server readback.")
        }

        let add = "Add to Favorites"
        let remove = "Remove from Favorites"
        let watch = "Mark Watched"
        let unwatch = "Mark Unwatched"
        let initial = try await control("state")
        openMenu(adjacent, playLabel: "Resume", favorite: remove, watched: watch)
        XCTAssertFalse(action("favorite", at: target).exists)
        cancelMenu(adjacent)
        let cancelled = try await control("state")
        XCTAssertEqual(cancelled.details, initial.details)
        XCTAssertTrue(cancelled.writes.isEmpty)
        XCTAssertTrue(cancelled.transport.isEmpty)

        openMenu(target, playLabel: "Play", favorite: add, watched: watch)
        attach(app.screenshot(), named: "Movie Search actions before Jellyfin changes")
        action("favorite", at: target).tap()
        _ = try await waitForReceipt { $0.writes.count == 1 && $0.details.count >= initial.details.count + 2 }
        openMenu(target, playLabel: "Play", favorite: remove, watched: watch)
        action("watched", at: target).tap()
        _ = try await waitForReceipt { $0.writes.count == 2 && $0.details.count >= initial.details.count + 4 }
        openMenu(target, playLabel: "Play", favorite: remove, watched: unwatch)
        attach(app.screenshot(), named: "Movie Search actions after Jellyfin readback")
        action("favorite", at: target).tap()
        _ = try await waitForReceipt { $0.writes.count == 3 && $0.details.count >= initial.details.count + 6 }
        openMenu(target, playLabel: "Play", favorite: add, watched: unwatch)
        action("watched", at: target).tap()
        let toggled = try await waitForReceipt { $0.writes.count == 4 && $0.details.count >= initial.details.count + 8 }
        openMenu(target, playLabel: "Play", favorite: add, watched: watch)
        cancelMenu(target)
        XCTAssertEqual(toggled.writes.map(\.method), ["POST", "POST", "DELETE", "DELETE"])
        XCTAssertEqual(toggled.writes.map(\.endpoint), [
            "/UserFavoriteItems", "/UserPlayedItems", "/UserFavoriteItems", "/UserPlayedItems",
        ])
        XCTAssertTrue(toggled.writes.allSatisfy { $0.item == target && $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(toggled.details.dropFirst(initial.details.count).allSatisfy {
            $0.item == target && $0.authorized && $0.status == 200
        })

        openMenu(adjacent, playLabel: "Resume", favorite: remove, watched: watch)
        _ = try await control("hold", method: "POST")
        action("watched", at: adjacent).tap()
        _ = try await waitForReceipt { $0.heldDetails == 1 }
        search.tap()
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: term.count) + "Preview")
        if keyboardSearch.isHittable { keyboardSearch.tap() }
        XCTAssertTrue(result(adjacent).waitForNonExistence(timeout: 8), app.debugDescription)
        _ = try await control("release", method: "POST")
        _ = try await waitForReceipt { $0.details.last?.item == adjacent && $0.details.count > toggled.details.count }
        XCTAssertTrue(result(target).waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(search.value as? String, "Preview")

        result(target).tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 6), app.debugDescription)
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(result(target).waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(search.value as? String, "Preview")
        let final = try await control("state")
        XCTAssertEqual(final.writes.count, 4, "An action whose result left the search must send no mutation.")
        XCTAssertEqual(final.wrongViewer, 0)
        XCTAssertTrue(final.transport.isEmpty)
    }

    // The pinned Add to Playlist action sends only the Movie from the selected Search result.
    @MainActor
    func testStockJellyfinIPhoneSearchMovieAddsOnlyToTheConfirmedPrivatePlaylist() async throws {
        struct Receipt: Decodable {
            struct Read: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
            }

            struct Write: Decodable {
                let method: String
                let path: String
                let item: String
                let status: Int
                let authorized: Bool
            }

            let writes: [Write]
            let playlistReads: [Read]
            let changedStock: Bool
            let wrongViewer: Int
            let transport: [TransportReport]
        }

        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_KEY"], let username = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_USER"],
              let password = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_PASSWORD"],
              let target = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_TARGET"], let adjacent = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_ADJACENT"],
              let destination = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_PLAYLIST"],
              let stale = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_OTHER_PLAYLIST"],
              let publicID = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_PUBLIC_PLAYLIST"],
              let peer = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_PEER_PLAYLIST"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Search Movie playlist fixture.")
        }

        func control(_ path: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "YES"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockTab("Search", in: app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
        let query = "Amber"
        search.tap()
        search.typeText(query)
        let keyboardSearch = app.keyboards.buttons["Search"].firstMatch
        if keyboardSearch.isHittable { keyboardSearch.tap() }

        let movie = app.buttons["catalog.item." + target].firstMatch
        let sibling = app.buttons["catalog.item." + adjacent].firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(sibling.exists)
        let menuAction = app.buttons["catalog.search.movie.playlist." + target].firstMatch
        let picker = app.navigationBars["Add to Playlist"]
        let selectedList = app.buttons["library-list.item." + destination].firstMatch
        let staleList = app.buttons["library-list.item." + stale].firstMatch

        func openMenu() {
            XCTAssertTrue(movie.isHittable, app.debugDescription)
            movie.press(forDuration: 0.9)
            XCTAssertTrue(menuAction.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(menuAction.label, "Add to Playlist")
            XCTAssertEqual(app.buttons["catalog.search.movie.play." + target].firstMatch.label, "Resume")
            XCTAssertFalse(app.buttons["catalog.search.movie.playlist." + adjacent].exists)
        }

        func openPicker() {
            openMenu()
            menuAction.tap()
            XCTAssertTrue(picker.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue(selectedList.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(staleList.exists)
            XCTAssertFalse(app.buttons["library-list.item." + publicID].exists)
            XCTAssertFalse(app.buttons["library-list.item." + peer].exists)
            let create = app.buttons["library-list.create"].firstMatch
            XCTAssertTrue(create.exists)
            XCTAssertFalse(create.isEnabled)
        }

        openMenu()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.15)).tap()
        XCTAssertTrue(menuAction.waitForNonExistence(timeout: 5), app.debugDescription)
        let menuCancelled = try await control("state")
        XCTAssertTrue(menuCancelled.writes.isEmpty && menuCancelled.playlistReads.isEmpty)

        openPicker()
        picker.buttons["Cancel"].tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(search.value as? String, query)
        let pickerCancelled = try await control("state")
        XCTAssertTrue(pickerCancelled.writes.isEmpty)

        openPicker()
        let changed = try await control("change-playlist", method: "POST")
        XCTAssertTrue(changed.changedStock)
        staleList.tap()
        XCTAssertTrue(app.staticTexts["This account doesn’t have permission for that action."].waitForExistence(timeout: 8), app.debugDescription)
        let denied = try await control("state")
        XCTAssertTrue(denied.writes.isEmpty)
        XCTAssertTrue(picker.exists)
        XCTAssertTrue(denied.playlistReads.dropFirst(changed.playlistReads.count).contains {
            $0.path == "/Playlists/" + stale && $0.authorized && $0.status == 200
        })

        attach(app.screenshot(), named: "Search playlist choice with stale destination denied")
        selectedList.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(movie.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(search.value as? String, query)
        let saved = try await control("state")
        XCTAssertEqual(saved.writes.count, 1)
        let write = try XCTUnwrap(saved.writes.first)
        XCTAssertEqual(write.path, "/Playlists/" + destination + "/Items")
        XCTAssertEqual(write.item, target)
        XCTAssertEqual(write.method, "POST")
        XCTAssertTrue(write.authorized && (200..<300).contains(write.status))
        XCTAssertEqual(saved.playlistReads.dropFirst(denied.playlistReads.count).filter {
            $0.path == write.path && $0.authorized && $0.status == 200
        }.count, 2, "Read the exact stock destination before committing and confirm the fresh membership afterward.")
        XCTAssertTrue(saved.transport.isEmpty)
        XCTAssertEqual(saved.wrongViewer, 0)

        movie.tap()
        let details = app.navigationBars["Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 6), app.debugDescription)
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(movie.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(search.value as? String, query)
        let final = try await control("state")
        XCTAssertEqual(final.writes.count, 1)
        XCTAssertTrue(final.transport.isEmpty)
    }

    // The pinned Episode Search menu passes a single leaf ID to Add to Playlist.
    @MainActor
    func testStockJellyfinIPhoneSearchEpisodeAddsOnlyTheSelectedLeafToThePrivatePlaylist() async throws {
        struct Receipt: Decodable {
            struct Read: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
            }

            struct Write: Decodable {
                let method: String
                let path: String
                let item: String
                let status: Int
                let authorized: Bool
            }

            let details: [SearchPlaybackReceipt.Detail]
            let writes: [Write]
            let playlistReads: [Read]
            let changedStock: Bool
            let wrongViewer: Int
            let transport: [TransportReport]
        }

        let fixture = ProcessInfo.processInfo.environment
        guard fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_MODE"] == "episode",
              let address = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_KEY"], let username = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_USER"],
              let password = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_PASSWORD"], let target = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_TARGET"],
              let adjacent = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_ADJACENT"], let parent = fixture["MOONFIN_SEARCH_PLAYLIST_EPISODE_PARENT"],
              let destination = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_PLAYLIST"], let stale = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_OTHER_PLAYLIST"],
              let publicID = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_PUBLIC_PLAYLIST"],
              let peer = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_PEER_PLAYLIST"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Search Episode playlist fixture.")
        }

        func control(_ path: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "YES"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockTab("Search", in: app)

        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
        let query = "Cobalt"
        search.tap()
        search.typeText(query)
        let keyboardSearch = app.keyboards.buttons["Search"].firstMatch
        if keyboardSearch.isHittable { keyboardSearch.tap() }
        let category = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        XCTAssertTrue(category.waitForExistence(timeout: 8), app.debugDescription)
        category.tap()
        XCTAssertTrue(app.buttons["Episodes"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        app.buttons["Episodes"].firstMatch.tap()

        let episode = app.buttons["catalog.item." + target].firstMatch
        let sibling = app.buttons["catalog.item." + adjacent].firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(sibling.exists)
        let menuAction = app.buttons["catalog.search.episode.playlist." + target].firstMatch
        let openSeries = app.buttons["catalog.search.episode.series." + target].firstMatch
        let picker = app.navigationBars["Add to Playlist"]
        let selectedList = app.buttons["library-list.item." + destination].firstMatch
        let staleList = app.buttons["library-list.item." + stale].firstMatch
        let details = app.navigationBars["Details"]

        func expectSearch() {
            XCTAssertTrue(episode.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(search.value as? String, query)
            XCTAssertEqual(category.value as? String, "Episodes")
        }

        func openMenu() {
            XCTAssertTrue(episode.isHittable, app.debugDescription)
            episode.press(forDuration: 0.9)
            XCTAssertTrue(menuAction.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(menuAction.label, "Add to Playlist")
            XCTAssertEqual(app.buttons["catalog.search.tv-title.play." + target].firstMatch.label, "Resume")
            XCTAssertEqual(openSeries.label, "Go to Series")
            XCTAssertFalse(app.buttons["catalog.search.episode.playlist." + adjacent].exists)
        }

        func openPicker() {
            openMenu()
            menuAction.tap()
            XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(selectedList.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(staleList.exists)
            XCTAssertFalse(app.buttons["library-list.item." + publicID].exists)
            XCTAssertFalse(app.buttons["library-list.item." + peer].exists)
            let create = app.buttons["library-list.create"].firstMatch
            XCTAssertTrue(create.exists)
            XCTAssertFalse(create.isEnabled)
        }

        openMenu()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.15)).tap()
        XCTAssertTrue(menuAction.waitForNonExistence(timeout: 5), app.debugDescription)
        let menuCancelled = try await control("state")
        XCTAssertTrue(menuCancelled.writes.isEmpty && menuCancelled.playlistReads.isEmpty)

        openPicker()
        picker.buttons["Cancel"].tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 6), app.debugDescription)
        expectSearch()
        let pickerCancelled = try await control("state")
        XCTAssertTrue(pickerCancelled.writes.isEmpty)

        openPicker()
        let changed = try await control("change-playlist", method: "POST")
        XCTAssertTrue(changed.changedStock)
        staleList.tap()
        XCTAssertTrue(app.staticTexts["This account doesn’t have permission for that action."].waitForExistence(timeout: 8),
                      app.debugDescription)
        let denied = try await control("state")
        XCTAssertTrue(denied.writes.isEmpty)
        XCTAssertTrue(picker.exists)
        XCTAssertTrue(denied.playlistReads.dropFirst(changed.playlistReads.count).contains {
            $0.path == "/Playlists/" + stale && $0.authorized && $0.status == 200
        })

        attach(app.screenshot(), named: "Episode Search playlist picker refused a newly public destination")
        selectedList.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10), app.debugDescription)
        expectSearch()
        let saved = try await control("state")
        XCTAssertEqual(saved.writes.count, 1)
        let write = try XCTUnwrap(saved.writes.first)
        XCTAssertEqual(write.path, "/Playlists/" + destination + "/Items")
        XCTAssertEqual(write.item, target)
        XCTAssertEqual(write.method, "POST")
        XCTAssertTrue(write.authorized && (200..<300).contains(write.status))
        XCTAssertEqual(saved.playlistReads.dropFirst(denied.playlistReads.count).filter {
            $0.path == write.path && $0.authorized && $0.status == 200
        }.count, 2)
        let checkedTitles = saved.details.dropFirst(denied.details.count)
        XCTAssertEqual(checkedTitles.map(\.item), [target, parent])
        XCTAssertTrue(checkedTitles.allSatisfy { $0.authorized && $0.status == 200 })
        XCTAssertTrue(saved.transport.isEmpty)
        XCTAssertEqual(saved.wrongViewer, 0)

        openMenu()
        openSeries.tap()
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Distant Watch"].exists)
        app.buttons["BackButton"].firstMatch.tap()
        expectSearch()

        episode.tap()
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Cobalt Playhead"].exists)
        app.buttons["BackButton"].firstMatch.tap()
        expectSearch()
        let final = try await control("state")
        XCTAssertEqual(final.writes.count, 1)
        XCTAssertTrue(final.transport.isEmpty)
    }

    // The pinned create dialog submits the entered title and the one selected Search item together.
    // test/ui/widgets/focus/context_action_hide_resume_test.dart
    // The pinned Library menu hides only the exact Movie with an unwatched bookmark.
    @MainActor
    func testStockJellyfinIPhoneLibraryHidesOnlyTheExactBookmarkedMovieFromHome() async throws {
        struct Stock: Decodable {
            struct Item: Decodable { let id: String; let title: String }
            let movieLibrary: String
            let seriesLibrary: String
            let items: [String: Item]
        }
        struct Receipt: Decodable {
            struct Detail: Decodable, Equatable { let item: String; let authorized: Bool; let status: Int }
            struct Event: Decodable { let event: String? }
            let details: [Detail]
            let writes: [Event]
            let otherWrites: [Event]
            let transport: [Event]
        }
        let fixture = ProcessInfo.processInfo.environment
        let keyPrefix = "MOONFIN_SEARCH_ACTIVITY_"
        guard fixture["MOONFIN_LIBRARY_ACTIVITY"] == "1",
              let url = fixture[keyPrefix + "URL"].flatMap(URL.init(string:)), url.host == "127.0.0.1",
              let key = fixture[keyPrefix + "KEY"], let raw = fixture[keyPrefix + "STOCK"],
              let user = fixture[keyPrefix + "USER"], let password = fixture[keyPrefix + "PASSWORD"] else {
            throw XCTSkip("Run the disposable stock iPhone Movie Library activity fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        let movie = try XCTUnwrap(stock.items["movie"])
        let fresh = try XCTUnwrap(stock.items["freshMovie"])
        let reserve = try XCTUnwrap(stock.items["reserveMovie"])
        let series = try XCTUnwrap(stock.items["targetParent"])
        let episode = try XCTUnwrap(stock.items["target"])
        let next = try XCTUnwrap(stock.items["nextTarget"])
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "YES"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: url, username: user, password: password)
        let resume = app.staticTexts["catalog.shelf.heading.builtin:resume"]
        let nextUp = app.staticTexts["catalog.shelf.heading.builtin:next"]
        let recentlyAdded = app.staticTexts["catalog.shelf.heading.builtin:latest"]
        func inShelf(_ item: Stock.Item, between first: XCUIElement, and second: XCUIElement) -> Bool {
            guard first.exists, second.exists else { return false }
            return app.buttons.matching(identifier: "catalog.item." + item.id).allElementsBoundByIndex.contains {
                $0.frame.midY > first.frame.maxY && $0.frame.midY < second.frame.minY
            }
        }
        func expectHome(_ movieVisible: Bool) {
            openStockTab("Home", in: app)
            for _ in 0..<4 where !recentlyAdded.exists { app.swipeUp() }
            XCTAssertTrue(resume.waitForExistence(timeout: 8) && nextUp.waitForExistence(timeout: 8)
                && recentlyAdded.waitForExistence(timeout: 8), app.debugDescription)
            let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                inShelf(movie, between: resume, and: nextUp) == movieVisible
                    && inShelf(reserve, between: resume, and: nextUp)
                    && inShelf(episode, between: resume, and: nextUp)
                    && inShelf(next, between: nextUp, and: recentlyAdded)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 8), .completed, app.debugDescription)
        }
        func openLibrary(_ id: String, _ name: String) {
            openStockTab("Libraries", in: app)
            let link = app.buttons["catalog.library." + id].firstMatch
            XCTAssertTrue(link.waitForExistence(timeout: 8), app.debugDescription)
            link.tap()
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
        }
        func flat(_ item: Stock.Item) -> XCUIElement { app.buttons["catalog.item." + item.id].firstMatch }
        let hide = app.buttons["catalog.library.hide-resume." + movie.id].firstMatch
        func openMenu(_ card: XCUIElement) {
            XCTAssertTrue(card.waitForExistence(timeout: 8) && card.isHittable, app.debugDescription)
            card.press(forDuration: 0.9)
            XCTAssertTrue(app.buttons["Add to Playlist"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        }
        func dismissMenu() {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.15)).tap()
            XCTAssertTrue(app.buttons["Add to Playlist"].firstMatch.waitForNonExistence(timeout: 6), app.debugDescription)
        }
        func assertNoActivity() {
            XCTAssertFalse(app.buttons["Hide from Continue Watching"].exists)
            XCTAssertFalse(app.buttons["Hide from Next Up"].exists)
        }
        expectHome(true)
        openLibrary(stock.seriesLibrary, "Home Hide Television")
        openMenu(flat(series))
        assertNoActivity()
        dismissMenu()
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8), app.debugDescription)
        openLibrary(stock.movieLibrary, "Search Activity Movies")
        let options = app.buttons["catalog.view-options"].firstMatch
        openMenu(flat(fresh))
        assertNoActivity()
        dismissMenu()
        let before = try await receipt()
        openMenu(flat(movie))
        XCTAssertEqual(hide.label, "Hide from Continue Watching")
        XCTAssertFalse(app.buttons["Hide from Next Up"].exists)
        dismissMenu()
        let cancelled = try await receipt()
        XCTAssertEqual(before.details, cancelled.details)
        XCTAssertTrue(cancelled.writes.isEmpty && cancelled.otherWrites.isEmpty && cancelled.transport.isEmpty)

        options.tap()
        let list = app.buttons["List"].firstMatch
        if !list.exists { app.buttons["View As"].firstMatch.tap() }
        XCTAssertTrue(list.waitForExistence(timeout: 6), app.debugDescription)
        list.tap()
        openMenu(flat(movie))
        XCTAssertTrue(hide.exists)
        dismissMenu()
        options.tap()
        let group = app.buttons["catalog.library.group"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 8), app.debugDescription)
        group.tap()
        app.buttons["Genres"].firstMatch.tap()
        let category = app.buttons["catalog.library.category"].firstMatch
        XCTAssertTrue(category.waitForExistence(timeout: 8), app.debugDescription)
        category.tap()
        app.buttons["Drama"].firstMatch.tap()
        let grouped = app.buttons["catalog.library.genre.Drama.item." + movie.id].firstMatch
        openMenu(grouped)
        XCTAssertEqual(category.label, "Drama")
        XCTAssertTrue(hide.waitForExistence(timeout: 6), app.debugDescription)
        hide.tap()
        XCTAssertTrue(hide.waitForNonExistence(timeout: 6), app.debugDescription)

        let deadline = ContinuousClock.now + .seconds(8)
        var hidden = try await receipt()
        while hidden.details.count == cancelled.details.count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(150))
            hidden = try await receipt()
        }
        let exactRead = hidden.details.dropFirst(cancelled.details.count)
        XCTAssertEqual(exactRead.map(\.item), [movie.id])
        XCTAssertTrue(exactRead.allSatisfy { $0.authorized && $0.status == 200 })
        openMenu(grouped)
        XCTAssertFalse(hide.exists)
        XCTAssertEqual(app.buttons["catalog.library.movie.play." + movie.id].firstMatch.label, "Resume")
        dismissMenu()
        grouped.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[movie.title].exists)
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(grouped.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(category.label, "Drama")
        expectHome(false)
        let final = try await receipt()
        XCTAssertTrue(final.writes.isEmpty && final.otherWrites.isEmpty && final.transport.isEmpty)
    }

    @MainActor
    func testStockJellyfinIPhoneSearchHidesOnlyTheSelectedLocalActivityWithoutResettingResume() async throws {
        struct Fixture: Decodable {
            struct Detail: Decodable {
                let item: String
                let authorized: Bool
                let status: Int
            }

            struct Receipt: Decodable {
                let details: [Detail]
                struct Write: Decodable { let method: String }
                struct Playback: Decodable { let event: String }

                let writes: [Write]
                let transport: [Playback]
            }

            struct Item: Decodable {
                let id: String
                let title: String
            }

            let items: [String: Item]
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SEARCH_ACTIVITY_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_SEARCH_ACTIVITY_KEY"], let user = env["MOONFIN_SEARCH_ACTIVITY_USER"],
              let password = env["MOONFIN_SEARCH_ACTIVITY_PASSWORD"], let raw = env["MOONFIN_SEARCH_ACTIVITY_STOCK"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Search activity visibility fixture.")
        }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(raw.utf8))
        let movie = try XCTUnwrap(fixture.items["movie"])
        let freshMovie = try XCTUnwrap(fixture.items["freshMovie"])
        let episode = try XCTUnwrap(fixture.items["target"])
        let sameSeries = try XCTUnwrap(fixture.items["sibling"])
        let next = try XCTUnwrap(fixture.items["nextTarget"])
        let nextSeriesBookmark = try XCTUnwrap(fixture.items["nextSibling"])
        let parent = try XCTUnwrap(fixture.items["freshParent"])
        let resumeSurvivor = try XCTUnwrap(fixture.items["survivor"])
        let nextSurvivor = try XCTUnwrap(fixture.items["nextSurvivor"])

        func receipt() async throws -> Fixture.Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Fixture.Receipt.self, from: data)
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "YES"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: user, password: password)

        let search = app.searchFields.firstMatch
        let keyboardSearch = app.keyboards.buttons["Search"].firstMatch
        let home = app.navigationBars["Home"]
        let resume = app.staticTexts["catalog.shelf.heading.builtin:resume"]
        let nextUp = app.staticTexts["catalog.shelf.heading.builtin:next"]
        let recentlyAdded = app.staticTexts["catalog.shelf.heading.builtin:latest"]
        func card(_ item: Fixture.Item) -> XCUIElement { app.buttons["catalog.item." + item.id].firstMatch }
        func inShelf(_ item: Fixture.Item, below heading: XCUIElement, above nextHeading: XCUIElement) -> Bool {
            guard heading.exists, nextHeading.exists else { return false }
            let lower = heading.frame.maxY
            let upper = nextHeading.frame.minY
            return app.buttons.matching(identifier: "catalog.item." + item.id).allElementsBoundByIndex.contains {
                $0.frame.midY > lower && $0.frame.midY < upper
            }
        }
        func lookup(_ item: Fixture.Item) {
            openStockTab("Search", in: app)
            XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
            search.tap()
            let old = search.value as? String ?? ""
            if old != item.title {
                let clear = search.buttons["Clear text"].firstMatch
                if clear.exists { clear.tap() }
                else if !old.isEmpty, old != search.placeholderValue {
                    search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
                }
                search.typeText(item.title)
            }
            if keyboardSearch.isHittable { keyboardSearch.tap() }
            XCTAssertTrue(card(item).waitForExistence(timeout: 10), app.debugDescription)
        }
        func action(_ item: Fixture.Item, _ row: String) -> XCUIElement {
            app.buttons["catalog.search.hide-" + row + "." + item.id].firstMatch
        }
        func dismissMenu(with item: Fixture.Item) {
            app.navigationBars["Search"].coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
            XCTAssertTrue(app.buttons["Add to Playlist"].firstMatch.waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(search.value as? String, item.title)
            XCTAssertTrue(card(item).exists)
        }
        func confirmHide(_ item: Fixture.Item, row: String, reads: [String]) async throws {
            lookup(item)
            card(item).press(forDuration: 0.9)
            let hide = action(item, row)
            XCTAssertTrue(hide.waitForExistence(timeout: 6), app.debugDescription)
            let before = try await receipt()
            dismissMenu(with: item)
            let cancelled = try await receipt()
            XCTAssertEqual(cancelled.details.count, before.details.count)
            XCTAssertTrue(cancelled.writes.isEmpty)

            card(item).press(forDuration: 0.9)
            XCTAssertTrue(hide.waitForExistence(timeout: 6), app.debugDescription)
            hide.tap()
            XCTAssertTrue(app.buttons["Add to Playlist"].firstMatch.waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(search.value as? String, item.title)
            XCTAssertTrue(card(item).exists)

            let deadline = ContinuousClock.now + .seconds(8)
            var current = try await receipt()
            while current.details.count < before.details.count + reads.count, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                current = try await receipt()
            }
            let validated = current.details.dropFirst(before.details.count)
            XCTAssertEqual(validated.map(\.item), reads)
            XCTAssertTrue(validated.allSatisfy { $0.authorized && $0.status == 200 })
            XCTAssertTrue(current.writes.isEmpty && current.transport.isEmpty)
        }
        func expectHome(movieVisible: Bool, episodeVisible: Bool, nextVisible: Bool,
                        nextSeriesResumeVisible: Bool? = nil) {
            openStockTab("Home", in: app)
            XCTAssertTrue(home.exists)
            for _ in 0..<4 where !recentlyAdded.exists { app.swipeUp() }
            XCTAssertTrue(resume.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(nextUp.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(recentlyAdded.waitForExistence(timeout: 8), app.debugDescription)
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                inShelf(movie, below: resume, above: nextUp) == movieVisible
                    && inShelf(episode, below: resume, above: nextUp) == episodeVisible
                    && inShelf(next, below: nextUp, above: recentlyAdded) == nextVisible
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
            XCTAssertTrue(inShelf(resumeSurvivor, below: resume, above: nextUp), app.debugDescription)
            XCTAssertTrue(inShelf(nextSurvivor, below: nextUp, above: recentlyAdded), app.debugDescription)
            if let nextSeriesResumeVisible {
                XCTAssertEqual(inShelf(nextSeriesBookmark, below: resume, above: nextUp), nextSeriesResumeVisible, app.debugDescription)
            }
        }

        expectHome(movieVisible: true, episodeVisible: true, nextVisible: true)
        lookup(freshMovie)
        card(freshMovie).press(forDuration: 0.9)
        XCTAssertTrue(app.buttons["Add to Playlist"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(action(freshMovie, "resume").exists)
        XCTAssertFalse(action(freshMovie, "next-up").exists)
        dismissMenu(with: freshMovie)

        try await confirmHide(movie, row: "resume", reads: [movie.id])
        expectHome(movieVisible: false, episodeVisible: true, nextVisible: true)
        try await confirmHide(episode, row: "resume", reads: [episode.id, try XCTUnwrap(fixture.items["targetParent"]).id])
        expectHome(movieVisible: false, episodeVisible: false, nextVisible: true, nextSeriesResumeVisible: true)
        lookup(sameSeries)
        card(sameSeries).press(forDuration: 0.9)
        XCTAssertTrue(app.buttons["Add to Playlist"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(action(sameSeries, "resume").exists)
        XCTAssertTrue(action(sameSeries, "next-up").exists)
        dismissMenu(with: sameSeries)
        try await confirmHide(next, row: "next-up", reads: [next.id, parent.id])
        expectHome(movieVisible: false, episodeVisible: false, nextVisible: false, nextSeriesResumeVisible: false)

        lookup(movie)
        card(movie).press(forDuration: 0.9)
        let resumeAction = app.buttons["catalog.search.movie.play." + movie.id].firstMatch
        XCTAssertTrue(resumeAction.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(resumeAction.label, "Resume")
        XCTAssertFalse(action(movie, "resume").exists)
        dismissMenu(with: movie)
        let final = try await receipt()
        XCTAssertTrue(final.writes.isEmpty && final.transport.isEmpty)
    }

    @MainActor
    func testStockJellyfinIPhoneEpisodeDetailsHidesOnlyTheSelectedSeriesActivity() async throws {
        struct Stock: Decodable {
            struct Item: Decodable { let id: String; let title: String }
            let seriesLibrary: String
            let items: [String: Item]
        }
        struct Receipt: Decodable {
            struct Detail: Decodable, Equatable { let item: String; let authorized: Bool; let status: Int }
            struct Event: Decodable { let event: String? }
            let details: [Detail]
            let writes: [Event]
            let otherWrites: [Event]
            let transport: [Event]
        }

        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_SEARCH_ACTIVITY_"
        guard env["MOONFIN_EPISODE_DETAILS_ACTIVITY"] == "1",
              let address = env[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env[prefix + "KEY"], let raw = env[prefix + "STOCK"],
              let user = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let peer = env["MOONFIN_EPISODE_DETAILS_PEER"],
              let peerPassword = env["MOONFIN_EPISODE_DETAILS_PEER_PASSWORD"] else {
            throw XCTSkip("Run the disposable stock iPhone Episode Details activity fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        let episode = try XCTUnwrap(stock.items["target"])
        let season = try XCTUnwrap(stock.items["targetSeason"])
        let series = try XCTUnwrap(stock.items["targetParent"])
        let nextEpisode = try XCTUnwrap(stock.items["nextTarget"])
        let nextSeries = try XCTUnwrap(stock.items["freshParent"])
        let sibling = try XCTUnwrap(stock.items["nextSibling"])
        let movie = try XCTUnwrap(stock.items["movie"])
        let nextSurvivor = try XCTUnwrap(stock.items["nextSurvivor"])

        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "YES"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: user, password: password)
        let resume = app.staticTexts["catalog.shelf.heading.builtin:resume"]
        let nextUp = app.staticTexts["catalog.shelf.heading.builtin:next"]
        let latest = app.staticTexts["catalog.shelf.heading.builtin:latest"]
        let back = app.buttons["BackButton"].firstMatch
        let hideResumeLabel = "Hide from Continue Watching"
        let hideNextLabel = "Hide from Next Up"

        func card(_ item: Stock.Item) -> XCUIElement { app.buttons["catalog.item." + item.id].firstMatch }
        func action(_ item: Stock.Item, _ row: String) -> XCUIElement {
            app.buttons["detail.episode.hide-" + row + "." + item.id].firstMatch
        }
        func inShelf(_ item: Stock.Item, below heading: XCUIElement, above nextHeading: XCUIElement) -> Bool {
            guard heading.exists, nextHeading.exists else { return false }
            return app.buttons.matching(identifier: "catalog.item." + item.id).allElementsBoundByIndex.contains {
                $0.frame.midY > heading.frame.maxY && $0.frame.midY < nextHeading.frame.minY
            }
        }
        func openVisibleTab(_ name: String) {
            let button = app.tabBars.buttons[name].firstMatch
            for _ in 0..<6 where !button.exists { app.swipeDown() }
            openStockTab(name, in: app)
        }
        func expectHome(resumeVisible: Bool, nextVisible: Bool, siblingVisible: Bool) {
            openVisibleTab("Home")
            for _ in 0..<4 where !latest.exists { app.swipeUp() }
            XCTAssertTrue(resume.waitForExistence(timeout: 8) && nextUp.waitForExistence(timeout: 8)
                && latest.waitForExistence(timeout: 8), app.debugDescription)
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                inShelf(episode, below: resume, above: nextUp) == resumeVisible
                    && inShelf(sibling, below: resume, above: nextUp) == siblingVisible
                    && inShelf(nextEpisode, below: nextUp, above: latest) == nextVisible
                    && inShelf(movie, below: resume, above: nextUp)
                    && inShelf(nextSurvivor, below: nextUp, above: latest)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
        }
        func reveal(_ element: XCUIElement) {
            for _ in 0..<5 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.waitForExistence(timeout: 8) && element.isHittable, app.debugDescription)
        }
        func openSeries(_ item: Stock.Item) {
            openVisibleTab("Libraries")
            let link = app.buttons["catalog.library." + stock.seriesLibrary].firstMatch
            XCTAssertTrue(link.waitForExistence(timeout: 8), app.debugDescription)
            link.tap()
            XCTAssertTrue(app.navigationBars["Home Hide Television"].waitForExistence(timeout: 8), app.debugDescription)
            reveal(card(item))
            card(item).tap()
            XCTAssertTrue(app.staticTexts[item.title].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        }
        func performHide(_ item: Stock.Item, row: String, reads: [Stock.Item], offersResume: Bool) async throws {
            let resumeAction = action(item, "resume")
            let nextAction = action(item, "next-up")
            let chosen = action(item, row)
            let title = row == "resume" ? hideResumeLabel : hideNextLabel
            let before = try await receipt()

            for dismiss in [true, false] {
                reveal(card(item))
                card(item).press(forDuration: 0.9)
                XCTAssertTrue(nextAction.waitForExistence(timeout: 6), app.debugDescription)
                XCTAssertEqual(resumeAction.exists, offersResume, app.debugDescription)
                XCTAssertEqual(chosen.label, title)
                if dismiss {
                    app.navigationBars.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).tap()
                } else {
                    chosen.tap()
                }
                XCTAssertTrue(chosen.waitForNonExistence(timeout: 6), app.debugDescription)
                XCTAssertTrue(card(item).exists)
                if dismiss {
                    let cancelled = try await receipt()
                    XCTAssertEqual(cancelled.details, before.details)
                    XCTAssertTrue(cancelled.writes.isEmpty && cancelled.otherWrites.isEmpty && cancelled.transport.isEmpty)
                }
            }

            let deadline = ContinuousClock.now + .seconds(8)
            var after = try await receipt()
            while after.details.count < before.details.count + reads.count, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                after = try await receipt()
            }
            let checks = after.details.dropFirst(before.details.count)
            XCTAssertEqual(checks.map(\.item), reads.map(\.id))
            XCTAssertTrue(checks.allSatisfy { $0.authorized && $0.status == 200 })
            XCTAssertTrue(after.writes.isEmpty && after.otherWrites.isEmpty && after.transport.isEmpty)
        }

        expectHome(resumeVisible: true, nextVisible: true, siblingVisible: true)
        openSeries(series)
        reveal(card(season))
        card(season).tap()
        XCTAssertTrue(app.staticTexts[season.title].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        try await performHide(episode, row: "resume", reads: [episode, series, season], offersResume: true)
        reveal(card(episode))
        card(episode).press(forDuration: 0.9)
        XCTAssertTrue(action(episode, "next-up").waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(action(episode, "resume").exists)
        app.navigationBars.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).tap()
        XCTAssertTrue(action(episode, "next-up").waitForNonExistence(timeout: 6), app.debugDescription)
        card(episode).tap()
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(play.label, "Resume")
        back.tap()
        XCTAssertTrue(card(episode).waitForExistence(timeout: 8), app.debugDescription)
        back.tap()
        back.tap()
        back.tap()
        expectHome(resumeVisible: false, nextVisible: true, siblingVisible: true)

        openVisibleTab("Settings")
        let detailStyle = app.descendants(matching: .any).matching(identifier: "settings.detailStyle").firstMatch
        reveal(detailStyle)
        detailStyle.tap()
        let modern = app.buttons["settings.detailStyle.style.modern"].firstMatch
        reveal(modern)
        modern.tap()
        back.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8), app.debugDescription)

        openSeries(nextSeries)
        let episodes = app.buttons["detail.tabs.episodes"].firstMatch
        reveal(episodes)
        episodes.tap()
        try await performHide(nextEpisode, row: "next-up", reads: [nextEpisode, nextSeries], offersResume: false)
        XCTAssertTrue(episodes.isSelected)
        back.tap()
        back.tap()
        expectHome(resumeVisible: false, nextVisible: false, siblingVisible: false)

        openVisibleTab("Settings")
        let account = app.buttons["Switch or Add Account"].firstMatch
        for _ in 0..<6 where !account.isHittable { app.swipeDown() }
        XCTAssertTrue(account.isHittable, app.debugDescription)
        account.tap()
        signInToStockJellyfin(in: app, address: address, username: peer, password: peerPassword)
        expectHome(resumeVisible: true, nextVisible: true, siblingVisible: true)
        let final = try await receipt()
        XCTAssertTrue(final.writes.isEmpty && final.otherWrites.isEmpty && final.transport.isEmpty)
    }

    @MainActor
    func testStockJellyfinIPhoneSearchCreatesPrivatePlaylistsWithExactlyOneMovieOrEpisode() async throws {
        struct Receipt: Decodable {
            struct CreatedList: Decodable {
                let id: String
                let name: String
                let owned: Bool
                let isPrivate: Bool
                let peerDenied: Bool
                let items: [String]
                let types: [String]
            }

            struct Write: Decodable {
                let method: String
                let path: String
                let name: String
                let items: [String]
                let authorized: Bool
                let status: Int
                let created: CreatedList
            }

            struct Read: Decodable {
                let path: String
                let authorized: Bool
                let status: Int
            }

            let details: [SearchPlaybackReceipt.Detail]
            let writes: [Write]
            let playlistReads: [Read]
            let wrongViewer: Int
            let transport: [TransportReport]
        }

        let fixture = ProcessInfo.processInfo.environment
        guard fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_MODE"] == "create",
              let address = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_KEY"], let username = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_USER"],
              let password = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_PASSWORD"],
              let movie = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_TARGET"], let episode = fixture["MOONFIN_SEARCH_PLAYLIST_CREATE_EPISODE"],
              let existing = fixture["MOONFIN_SEARCH_MOVIE_PLAYLIST_PLAYLIST"],
              let parent = fixture["MOONFIN_SEARCH_PLAYLIST_EPISODE_PARENT"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Search create-playlist fixture.")
        }

        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "YES"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockTab("Search", in: app)

        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
        let keyboardSearch = app.keyboards.buttons["Search"].firstMatch
        func enterSearch(_ query: String, replacing previous: String = "") {
            search.tap()
            search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count) + query)
            if keyboardSearch.isHittable { keyboardSearch.tap() }
        }

        let picker = app.navigationBars["Add to Playlist"]
        let nameField = app.textFields["library-list.name"].firstMatch
        let create = app.buttons["library-list.create"].firstMatch
        func result(_ id: String) -> XCUIElement { app.buttons["catalog.item." + id].firstMatch }

        func openPicker(for id: String, type: String, title: String) {
            let card = result(id)
            XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
            card.press(forDuration: 0.9)
            let add = app.buttons["catalog.search." + type.lowercased() + ".playlist." + id].firstMatch
            XCTAssertTrue(add.waitForExistence(timeout: 6), app.debugDescription)
            add.tap()
            XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(nameField.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(app.staticTexts["library-list.seed-title"].firstMatch.label, title)
            XCTAssertTrue(app.buttons["library-list.item." + existing].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(create.isEnabled)
        }

        func cancelDraft(for id: String, type: String, title: String, query: String, writes: Int) async throws {
            openPicker(for: id, type: type, title: title)
            nameField.tap()
            nameField.typeText("Discard " + type + " Queue")
            XCTAssertTrue(create.isEnabled)
            picker.buttons["Cancel"].tap()
            XCTAssertTrue(picker.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(result(id).waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(search.value as? String, query)
            let state = try await receipt()
            XCTAssertEqual(state.writes.count, writes)
        }

        func createPlaylist(for id: String, type: String, title: String, name: String, query: String,
                            expectedItemReads: [String], previous: Receipt) async throws -> Receipt {
            openPicker(for: id, type: type, title: title)
            nameField.tap()
            nameField.typeText(" " + name + " ")
            XCTAssertTrue(create.isEnabled)
            create.tap()
            XCTAssertTrue(picker.waitForNonExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(result(id).waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(search.value as? String, query)
            let state = try await receipt()
            XCTAssertEqual(state.writes.count, previous.writes.count + 1)
            let write = try XCTUnwrap(state.writes.last)
            XCTAssertEqual(write.path, "/Playlists")
            XCTAssertEqual(write.method, "POST")
            XCTAssertEqual(write.name, name)
            XCTAssertEqual(write.items, [id])
            XCTAssertTrue(write.authorized && (200..<300).contains(write.status))
            XCTAssertEqual(write.created.name, name)
            XCTAssertEqual(write.created.items, [id])
            XCTAssertEqual(write.created.types, [type])
            XCTAssertTrue(write.created.isPrivate && write.created.owned && write.created.peerDenied)

            let reads = state.details.dropFirst(previous.details.count)
            XCTAssertEqual(reads.map(\.item), expectedItemReads + [write.created.id])
            XCTAssertTrue(reads.allSatisfy { $0.authorized && $0.status == 200 })
            let playlistPath = "/Playlists/" + write.created.id
            let playlistReads = state.playlistReads.dropFirst(previous.playlistReads.count)
            for suffix in ["", "/Users", "/Items"] {
                XCTAssertTrue(playlistReads.contains { $0.path == playlistPath + suffix && $0.authorized && $0.status == 200 })
            }
            XCTAssertEqual(state.wrongViewer, 0)
            XCTAssertTrue(state.transport.isEmpty)
            return state
        }

        enterSearch("Amber")
        try await cancelDraft(for: movie, type: "Movie", title: "Amber Matinee", query: "Amber", writes: 0)
        let deniedMovie = try await receipt()
        _ = try await createPlaylist(for: movie, type: "Movie", title: "Amber Matinee", name: "One Movie Queue",
                                     query: "Amber", expectedItemReads: [movie], previous: deniedMovie)

        enterSearch("Cobalt", replacing: "Amber")
        let category = app.descendants(matching: .any)["catalog.search.category"].firstMatch
        XCTAssertTrue(category.waitForExistence(timeout: 8), app.debugDescription)
        category.tap()
        XCTAssertTrue(app.buttons["Episodes"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        app.buttons["Episodes"].firstMatch.tap()
        try await cancelDraft(for: episode, type: "Episode", title: "Cobalt Playhead", query: "Cobalt", writes: 1)
        let deniedEpisode = try await receipt()
        _ = try await createPlaylist(for: episode, type: "Episode", title: "Cobalt Playhead", name: "One Episode Queue",
                                     query: "Cobalt", expectedItemReads: [episode, parent], previous: deniedEpisode)
        XCTAssertEqual(category.value as? String, "Episodes")

        result(episode).tap()
        let details = app.navigationBars["Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8), app.debugDescription)
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(result(episode).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(search.value as? String, "Cobalt")
        XCTAssertEqual(category.value as? String, "Episodes")
        let final = try await receipt()
        XCTAssertEqual(final.writes.count, 2)
        XCTAssertTrue(final.transport.isEmpty)
    }

    @MainActor
    func testHardwareKeyboardOpensPlaybackInformationAndReturnsToTheTitle() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO"]
        app.launch()
        openKeyboardFixtureMovie(in: app)
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 8))

        app.typeKey("i", modifierFlags: [])
        let info = app.navigationBars["Playback Info"]
        XCTAssertTrue(info.waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        XCTAssertTrue(info.waitForNonExistence(timeout: 8))

        app.typeKey("h", modifierFlags: [])
        XCTAssertTrue(play.waitForExistence(timeout: 8))
    }

    @MainActor
    func testLocalPlaybackShowsNativeStreamInformation() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        let featured = app.buttons["The Silent Coast"].firstMatch
        XCTAssertTrue(featured.waitForExistence(timeout: 10), app.debugDescription)
        featured.tap()
        openPlayback(in: app)

        let moving = try waitForInitialChrome(in: app)
        tap(moving.transport, in: app)
        let paused = try waitForChrome(in: app, paused: true)
        openPlaybackInfo(in: app, chrome: paused, resolution: "960 × 540")
        _ = try returnFromPlaybackInfo(in: app, before: paused, paused: true)
        await closeNativePlayer(in: app, returningTo: "The Silent Coast")
    }

    @MainActor
    func testStockJellyfinIPhoneTouchReturnsFromPlaybackInfo() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], !key.isEmpty,
              let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let library = fixture["MOONFIN_BROWSE_SEARCH_OWNED"],
              let item = fixture["MOONFIN_BROWSE_SEARCH_FRESH"],
              let source = fixture["MOONFIN_BROWSE_SEARCH_FRESH_SOURCE"],
              let entryMode = fixture["MOONFIN_IPHONE_INFO_TOUCH"], ["moving", "paused"].contains(entryMode) else {
            throw XCTSkip("Run the disposable stock iPhone Playback Info touch fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait

        func reports() async throws -> [TransportReport] {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(TransportReceipt.self, from: data).transport
        }

        func waitForReport(after count: Int = 0, file: StaticString = #filePath, line: UInt = #line,
                           matching predicate: (TransportReport) -> Bool) async throws -> TransportReport {
            let deadline = ContinuousClock.now + .seconds(16)
            var events = try await reports()
            while !events.dropFirst(count).contains(where: predicate), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                events = try await reports()
            }
            return try XCTUnwrap(events.dropFirst(count).first(where: predicate),
                                 "Stock Jellyfin did not report the expected playback operation.", file: file, line: line)
        }

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "NO", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        openStockTitle(in: app, address: address, username: username, password: password, library: library, item: item)
        openPlayback(in: app)

        let start = try await waitForReport { $0.event == "start" && $0.status == 204 }
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.source, source)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertTrue(start.authorized)
        func isCurrent(_ report: TransportReport) -> Bool {
            report.item == item && report.source == source && report.session == session && report.authorized
        }

        let moving = try waitForInitialChrome(in: app)
        let beginsPaused = entryMode == "paused"
        var before = moving
        if beginsPaused {
            let count = try await reports().count
            tap(moving.transport, in: app)
            before = try waitForChrome(in: app, paused: true)
            _ = try await waitForReport(after: count) { $0.event == "progress" && $0.paused == true && isCurrent($0) }
        }
        let beforeSheet = try await reports().count
        openPlaybackInfo(in: app, chrome: before, resolution: "320 × 180")
        let after = try returnFromPlaybackInfo(in: app, before: before, paused: beginsPaused)
        let roundTrip = try await reports()
        XCTAssertFalse(roundTrip.dropFirst(beforeSheet).contains {
            $0.event == "stop" || ($0.event == "progress" && $0.paused == !beginsPaused)
        }, "The sheet must preserve the original transport intent and session.")

        if beginsPaused {
            tap(after.transport, in: app)
            _ = try waitForChrome(in: app, paused: false)
            _ = try await waitForReport(after: roundTrip.count) { $0.event == "progress" && $0.paused == false && isCurrent($0) }
        } else {
            tap(after.transport, in: app)
            let paused = try waitForChrome(in: app, paused: true)
            _ = try await waitForReport(after: roundTrip.count) { $0.event == "progress" && $0.paused == true && isCurrent($0) }
            let beforeResume = try await reports().count
            tap(paused.transport, in: app)
            _ = try waitForChrome(in: app, paused: false)
            _ = try await waitForReport(after: beforeResume) { $0.event == "progress" && $0.paused == false && isCurrent($0) }
        }

        await closeNativePlayer(in: app, returningTo: "Amber Preview")
        let stopped = try await waitForReport { $0.event == "stop" && $0.status == 204 && isCurrent($0) }
        let events = try await reports()
        XCTAssertEqual(events.filter { $0.event == "start" }.map(\.session), [session])
        XCTAssertEqual(events.filter { $0.event == "stop" }.map(\.session), [session])
        XCTAssertTrue(events.filter { ["start", "progress", "stop"].contains($0.event) }.allSatisfy(isCurrent))
        XCTAssertTrue(events.contains { $0.event == "stream" && $0.item == item && $0.authorized && [200, 206].contains($0.status) })
        XCTAssertGreaterThan(try XCTUnwrap(stopped.position), try XCTUnwrap(start.position))
    }

    @MainActor
    func testStockJellyfinIPhonePictureInPictureKeepsTheOriginalEDLSession() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let mode = fixture["MOONFIN_IPHONE_PIP"], ["foreground", "manual", "automatic"].contains(mode),
              let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let item = fixture["MOONFIN_TV_PLAYBACK_INFO_ITEM"], let source = fixture["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let edition = fixture["MOONFIN_TV_PLAYBACK_INFO_CUT"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Picture in Picture fixture.")
        }
        let supportsPiP = AVPictureInPictureController.isPictureInPictureSupported()
        if mode != "foreground", !supportsPiP {
            throw XCTSkip("AVKit reports no Picture in Picture support on this device.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait

        func reports() async throws -> [SubtitleReport] {
            try await stockSubtitleReports(address: address, key: key)
        }
        func waitForReport(after count: Int = 0, matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
            let deadline = ContinuousClock.now + .seconds(18)
            repeat {
                if let result = try await reports().dropFirst(count).first(where: predicate) { return result }
                try await Task.sleep(for: .milliseconds(200))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as SubtitleReport?, "Expected the authorized stock Jellyfin playback report.")
        }

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        let title = "Playback Diagnostics Fixture"
        openStockResultFromSearch(title, item: item, in: app)
        let version = app.buttons["detail.version"].firstMatch
        for _ in 0..<4 where !version.isHittable { app.swipeUp() }
        XCTAssertTrue(version.isHittable, app.debugDescription)
        version.tap()
        let selected = app.buttons[edition].firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 8), app.debugDescription)
        selected.tap()
        for _ in 0..<6 where !app.buttons["detail.play"].isHittable { app.swipeDown() }
        openPlayback(in: app)

        let start = try await waitForReport { $0.event == "start" && $0.status == 204 }
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, 4, accuracy: 0.4)
        func isCurrent(_ report: SubtitleReport) -> Bool {
            report.authorized && report.item == item && report.source == source && report.session == session
        }
        XCTAssertTrue(isCurrent(start))
        _ = try waitForInitialChrome(in: app)
        let anchor = try await waitForReport { $0.event == "progress" && isCurrent($0) && ($0.ticks ?? 0) > 45_000_000 && $0.paused == false }
        let position = try XCTUnwrap(anchor.ticks)
        let prior = try await reports()

        let inline = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label ==[cd] %@",
                                                     "PIP Button", "minimize video")).firstMatch
        if mode == "foreground" {
            if !supportsPiP { XCTAssertFalse(inline.exists) }
            XCUIDevice.shared.press(.home)
            let backgrounds = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.state == .runningBackground || app.state == .runningBackgroundSuspended
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [backgrounds], timeout: 8), .completed)
            app.activate()
        } else {
            if mode != "automatic" {
                if !inline.isHittable { tapPicture(in: app) }
                XCTAssertTrue(inline.wait(for: \.isHittable, toEqual: true, timeout: 6), app.debugDescription)
                inline.tap()
            }
            XCUIDevice.shared.press(.home)
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let floating = springboard.windows["PIP-SBInteractionPassThroughView"]
            XCTAssertTrue(floating.waitForExistence(timeout: 8), springboard.debugDescription)
            _ = try await waitForReport(after: prior.count) {
                $0.event == "progress" && isCurrent($0) && ($0.ticks ?? 0) > position + 10_000_000 && $0.paused == false
            }
            let action = floating.buttons["Restore fullscreen"].firstMatch
            if !action.exists { floating.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.65)).tap() }
            XCTAssertTrue(action.waitForExistence(timeout: 4), springboard.debugDescription)
            let frame = action.frame
            XCTAssertFalse(frame.isEmpty)
            springboard.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            XCTAssertTrue(floating.waitForNonExistence(timeout: 8))
        }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))

        let moving = nativeTransport(in: app, paused: false).firstMatch
        let paused = nativeTransport(in: app, paused: true).firstMatch
        if !moving.exists && !paused.exists { tapPicture(in: app) }
        if paused.exists { PlaybackChromeUITests.tapNativeTransport(paused, until: moving, in: app) }
        let current = try await waitForReport(after: prior.count) {
            $0.event == "progress" && isCurrent($0) && ($0.ticks ?? 0) > position + 10_000_000 && $0.paused == false
        }
        XCTAssertGreaterThan(try XCTUnwrap(current.ticks), position)
        let beforeClose = try await reports()
        XCTAssertFalse(beforeClose.contains { $0.event == "stop" })
        await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true)
        let stopped = try await waitForReport { $0.event == "stop" && isCurrent($0) && $0.status == 204 }
        XCTAssertGreaterThan(try XCTUnwrap(stopped.ticks), position)
        let events = try await reports()
        XCTAssertEqual(events.filter { $0.event == "start" }.map(\.session), [session])
        XCTAssertEqual(events.filter { $0.event == "stop" }.map(\.session), [session])
        XCTAssertEqual(events.filter { $0.event == "negotiate" }.count, prior.filter { $0.event == "negotiate" }.count)
        XCTAssertTrue(events.contains { $0.event == "edl" && $0.item == item && $0.source == source && $0.status == 200 && $0.authorized })
        XCTAssertTrue(events.contains { $0.event == "stream" && $0.item == item && [200, 206].contains($0.status) && $0.authorized })
        XCTAssertTrue(events.filter { ["start", "progress", "stop"].contains($0.event) }.allSatisfy(isCurrent))
    }

    @MainActor
    func testStockJellyfinIPhoneControlsLockExposesTheAccessibleUnlockTarget() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let mode = fixture["MOONFIN_IPHONE_CONTROLS_LOCK"], ["standard", "larger"].contains(mode),
              let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"], let item = fixture["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = fixture["MOONFIN_TV_PLAYBACK_INFO_SOURCE"], let edition = fixture["MOONFIN_TV_PLAYBACK_INFO_CUT"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Controls Lock fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait

        func reports() async throws -> [SubtitleReport] {
            try await stockSubtitleReports(address: address, key: key)
        }
        func wait(_ message: String, after count: Int = 0, matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
            let deadline = ContinuousClock.now + .seconds(18)
            repeat {
                if let event = try await reports().dropFirst(count).first(where: predicate) { return event }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as SubtitleReport?, message)
        }
        func setTextSize(_ size: String, expected: String) async throws {
            struct ContentSize: Decodable { let size: String }
            var request = URLRequest(url: address.appending(path: "fixture/controls-lock-text/" + size))
            request.httpMethod = "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertEqual(try JSONDecoder().decode(ContentSize.self, from: data).size, expected)
        }

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockTab("Settings", in: app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
        search.tap()
        search.typeText("Resume from Last Position")
        let resume = app.buttons["settings.search.result.resume"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 6), app.debugDescription)
        resume.tap()
        let setting = app.switches["settings.playback.controlsLock"].firstMatch
        for _ in 0..<4 where !setting.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(setting.isHittable, app.debugDescription)
        XCTAssertEqual(setting.value as? String, "0")
        let switchControl = setting.switches.firstMatch
        if switchControl.exists { switchControl.tap() }
        else { setting.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap() }
        XCTAssertEqual(setting.value as? String, "1")

        let title = "Playback Diagnostics Fixture"
        openStockResultFromSearch(title, item: item, in: app)
        let version = app.buttons["detail.version"].firstMatch
        for _ in 0..<4 where !version.isHittable { app.swipeUp() }
        XCTAssertTrue(version.isHittable, app.debugDescription)
        version.tap()
        let selected = app.buttons[edition].firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 8), app.debugDescription)
        selected.tap()
        for _ in 0..<6 where !app.buttons["detail.play"].isHittable { app.swipeDown() }
        openPlayback(in: app)
        let start = try await wait("The authorized selected original must start.") { $0.event == "start" && $0.status == 204 }
        let session = try XCTUnwrap(start.session)
        func current(_ event: SubtitleReport) -> Bool {
            event.authorized && event.item == item && event.source == source && event.session == session
        }
        XCTAssertTrue(current(start))
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, 4, accuracy: 0.4)
        let chrome = try waitForInitialChrome(in: app)
        let unlock = app.buttons["playback.controlsLock.unlock"].firstMatch
        XCTAssertFalse(unlock.exists)
        let lock = app.buttons["playback.controlsLock.lock"].firstMatch
        XCTAssertTrue(lock.exists && app.showsPlaybackControl(in: lock.frame), app.debugDescription)
        lock.tap()
        XCTAssertTrue(unlock.waitForExistence(timeout: 4), app.debugDescription)
        let regular = unlock.frame
        XCTAssertTrue(app.showsPlaybackControl(in: regular), "The unlock instruction must be present in rendered pixels.")
        continueAfterFailure = true
        XCTAssertGreaterThanOrEqual(regular.height, 44, "The printed unlock hint needs a 44-point hit region.")
        XCTAssertGreaterThanOrEqual(regular.width, 44)
        XCTAssertEqual(unlock.label, "Unlock playback controls", "The accessible action names the result of activation.")
        continueAfterFailure = false
        let regularSize = String(format: "%.1f × %.1f pt", regular.width, regular.height)
        attach(app.screenshot(), named: "Controls Lock at standard system text size, \(regularSize)")

        func assertOnlyUnlockIsAvailable() {
            XCTAssertEqual(app.buttons.matching(identifier: "playback.controlsLock.unlock").count, 1)
            for name in ["Play/Pause", "Close Button", "playback-close", "playback.controlsLock.transport",
                         "playback.information.open", "playback.controlsLock.lock", "playback.airPlay"] {
                XCTAssertFalse(app.buttons[name].exists, "Locked controls must hide \(name) from the accessibility tree.")
            }
            XCTAssertFalse(app.sliders["playback.videoTimeline.slider"].exists)
        }
        assertOnlyUnlockIsAvailable()
        tap(chrome.transport, in: app)
        tap(chrome.close, in: app)
        XCTAssertTrue(unlock.exists)
        assertOnlyUnlockIsAvailable()

        if mode == "larger" {
            try await setTextSize("larger", expected: "accessibility-extra-extra-extra-large")
            let enlarged = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                unlock.exists && unlock.frame.height > regular.height + 8 && app.showsPlaybackControl(in: unlock.frame)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [enlarged], timeout: 5), .completed, app.debugDescription)
            let frame = unlock.frame
            XCTAssertGreaterThanOrEqual(frame.minX, app.frame.minX + 15)
            XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX - 15)
            XCTAssertLessThan(frame.minY, app.frame.minY + app.frame.height / 4)
            XCTAssertTrue(app.frame.contains(frame))
            XCTAssertEqual(unlock.label, "Unlock playback controls")
            let enlargedSize = String(format: "%.1f × %.1f pt", frame.width, frame.height)
            attach(app.screenshot(), named: "Fully visible unlock target at the largest system text size, \(enlargedSize)")
        } else {
            XCTAssertGreaterThan(regular.midX, app.frame.midX)
            XCTAssertLessThan(regular.minY, app.frame.minY + app.frame.height / 4)
        }
        tapPicture(in: app)
        XCTAssertTrue(unlock.waitForExistence(timeout: 4), app.debugDescription)
        try app.performAccessibilityAudit(for: [.hitRegion, .textClipped]) { issue in
            issue.element?.identifier != "playback.controlsLock.unlock"
        }
        tapPicture(in: app)
        XCTAssertTrue(unlock.waitForExistence(timeout: 4), app.debugDescription)
        unlock.tap()
        XCTAssertTrue(unlock.exists, "A touch tap alone must keep the screen locked.")
        assertOnlyUnlockIsAvailable()
        let whileLocked = try await reports()
        XCTAssertFalse(whileLocked.contains { $0.event == "stop" || ($0.event == "progress" && $0.paused == true) })
        unlock.press(forDuration: 0.9)
        let transport = app.buttons["playback.controlsLock.transport"].firstMatch
        XCTAssertTrue(transport.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(transport.label, "Pause")
        XCTAssertFalse(unlock.exists)
        XCTAssertFalse(app.buttons["Play/Pause"].exists)
        if mode == "larger" { try await setTextSize("standard", expected: "large") }

        transport.tap()
        let paused = try await wait("Only the restored transport may pause the exact original.", after: whileLocked.count) {
            $0.event == "progress" && current($0) && $0.paused == true
        }
        XCTAssertGreaterThan(try XCTUnwrap(paused.ticks), try XCTUnwrap(start.ticks))
        XCTAssertEqual(transport.label, "Play")
        transport.tap()
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.showsPlaybackControl(in: close.frame), "The restored Close control must be visible.")
        close.tap()
        XCTAssertTrue(app.buttons["detail.play"].wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[title].firstMatch.exists)
        let stop = try await wait("Native Close must report one accepted Stop for the exact original.") {
            $0.event == "stop" && $0.status == 204 && current($0)
        }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(stop.ticks), try XCTUnwrap(paused.ticks))
        let ended = try await reports()
        XCTAssertEqual(ended.filter { $0.event == "negotiate" }.map(\.item), [item])
        XCTAssertEqual(ended.filter { $0.event == "start" }.compactMap(\.session), [session])
        XCTAssertEqual(ended.filter { $0.event == "stop" }.compactMap(\.session), [session])
        XCTAssertTrue(ended.filter { ["start", "progress", "stop"].contains($0.event) }.allSatisfy(current))
        XCTAssertTrue(ended.contains { $0.event == "edl" && $0.item == item && $0.source == source && $0.status == 200 && $0.authorized })
    }

    @MainActor
    func testStockJellyfinIPhoneCaptionFillFollowsTheViewerAndOutput() async throws {
        try await verifyStockJellyfinIPhoneCaptionProfiles(.fill)
    }

    @MainActor
    func testStockJellyfinIPhoneCaptionBackgroundFollowsTheViewerAndOutput() async throws {
        try await verifyStockJellyfinIPhoneCaptionProfiles(.background)
    }

    @MainActor
    func testStockJellyfinIPhonePrimarySubtitlePositionUsesPictureHeight() async throws {
        try await verifyStockJellyfinIPhoneCaptionProfiles(.position)
    }

    @MainActor
    func testStockJellyfinIPhonePrimarySubtitleSizeScalesTheOriginalCue() async throws {
        try await verifyStockJellyfinIPhoneCaptionProfiles(.size)
    }

    private enum IPhoneCaptionProfileCheck: String { case fill, background, position, size }

    // The reference saves subtitle appearance and position for each viewer and output.
    @MainActor
    private func verifyStockJellyfinIPhoneCaptionProfiles(_ check: IPhoneCaptionProfileCheck) async throws {
        let fixture = ProcessInfo.processInfo.environment
        let mode = "MOONFIN_IPHONE_CAPTION_" + check.rawValue.uppercased()
        let checksBackground = check == .background
        let checksPosition = check == .position
        let checksSize = check == .size
        guard fixture[mode] == "1",
              let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"], let viewer = fixture["MOONFIN_TV_CAPTION_PRIMARY_ID"],
              let peer = fixture["MOONFIN_TV_CAPTION_PEER_NAME"], let peerPassword = fixture["MOONFIN_TV_CAPTION_PEER_PASSWORD"],
              let peerID = fixture["MOONFIN_TV_CAPTION_PEER_ID"], let item = fixture["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = fixture["MOONFIN_TV_PLAYBACK_INFO_SOURCE"], let edition = fixture["MOONFIN_TV_PLAYBACK_INFO_CUT"],
              let textTracks = fixture["MOONFIN_TV_PRIMARY_TEXT_TRACKS"] else {
            throw XCTSkip("Run the corresponding disposable stock Jellyfin iPhone caption appearance fixture.")
        }
        struct TextTracks: Decodable {
            let primary: Int
            let primaryName: String
            let secondary: Int
            let secondaryName: String
        }
        let tracks = try JSONDecoder().decode(TextTracks.self, from: Data(textTracks.utf8))
        continueAfterFailure = false

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO", "-applyEDL", "YES",
                               "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)

        let appearance = app.navigationBars["Subtitle Appearance"]
        let fill = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Text Fill Color' OR label BEGINSWITH 'Text Color'")).firstMatch
        let background = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Background Color'")).firstMatch
        let position = app.descendants(matching: .any)["settings.captions.verticalOffset"].firstMatch
        let size = app.descendants(matching: .any)["settings.captions.textSize"].firstMatch
        let separate = app.switches["captions.hdr.toggle"].firstMatch
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }
        func openAppearance() {
            if appearance.exists { return }
            openStockTab("Settings", in: app)
            let result = app.buttons["settings.search.result.subtitles"].firstMatch
            if !result.isHittable {
                let search = app.searchFields.firstMatch
                tap(search)
                if search.value as? String != "Subtitle Appearance" { search.typeText("Subtitle Appearance") }
            }
            tap(result)
            XCTAssertTrue(appearance.waitForExistence(timeout: 10), app.debugDescription)
        }
        func openRootSettings() {
            if appearance.exists { tap(appearance.buttons.firstMatch) }
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8), app.debugDescription)
        }
        func assertChoice(_ label: String, in control: XCUIElement, message: String) {
            let labelOrValue = label.hasSuffix("%")
                ? NSPredicate(format: "value == %@ OR label == %@ OR label ENDSWITH %@", label, label, ", " + label)
                : NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", label, label)
            let condition = NSPredicate { _, _ in
                control.exists && (labelOrValue.evaluate(with: control) || control.staticTexts[label].exists)
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: condition, object: control)],
                                          timeout: 5), .completed, message + "\n" + app.debugDescription)
        }
        func choose(_ label: String, from control: XCUIElement) {
            tap(control)
            let row = app.buttons[label].firstMatch
            let alternate = app.staticTexts[label].firstMatch
            if row.waitForExistence(timeout: 2) { tap(row) }
            else { tap(alternate) }
            assertChoice(label, in: control, message: "The selected native picker value should be visible.")
        }
        func choosePosition(_ percent: String) {
            for _ in 0..<4 where !position.isHittable { app.swipeUp(velocity: .slow) }
            choose(percent, from: position)
        }
        func switchToPeer() {
            openStockTab("Settings", in: app)
            tap(app.buttons["Switch or Add Account"].firstMatch)
            signInToStockJellyfin(in: app, address: address, username: peer, password: peerPassword)
        }

        @discardableResult
        func playAndVerifyFill(_ expected: IPhoneCaptionFillColor, viewer expectedViewer: String,
                               background expectedBackground: IPhoneCaptionBackground? = nil) async throws
            -> (primaryY: CGFloat, secondaryGap: CGFloat?, pictureHeight: CGFloat, glyphHeight: CGFloat, captionBottom: CGFloat) {
            openRootSettings()
            let title = "Playback Diagnostics Fixture"
            openStockResultFromSearch(title, item: item, in: app)
            let version = app.buttons["detail.version"].firstMatch
            for _ in 0..<4 where !version.isHittable { app.swipeUp() }
            tap(version)
            tap(app.buttons[edition].firstMatch)
            assertChoice(edition, in: version, message: "Playback should use the selected edition.")
            let play = app.buttons["detail.play"].firstMatch
            for _ in 0..<5 where !play.isHittable { app.swipeDown() }
            let prior = try await stockSubtitleReports(address: address, key: key).count
            func receipt() async throws -> [SubtitleReport] {
                Array(try await stockSubtitleReports(address: address, key: key).dropFirst(prior))
            }
            openPlayback(in: app)
            let captions = app.buttons["playback.externalSubtitles"].firstMatch
            func openCaptions() {
                if !captions.isHittable { tapPicture(in: app) }
                tap(captions)
            }
            func chooseCaption(_ name: String) {
                let text = app.buttons[name].firstMatch
                XCTAssertTrue(text.waitForExistence(timeout: 6), app.debugDescription)
                for _ in 0..<3 where text.isHittable {
                    text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    if text.waitForNonExistence(timeout: 2) { break }
                }
                XCTAssertFalse(text.exists, "Choosing the exact track must dismiss its native menu.")
            }
            openCaptions()
            chooseCaption(tracks.primaryName)
            if checksPosition {
                openCaptions()
                tap(app.buttons["playback.secondarySubtitle"].firstMatch)
                chooseCaption(tracks.secondaryName)
            }
            let cue = app.staticTexts["playback.subtitleText"].firstMatch
            XCTAssertTrue(cue.waitForExistence(timeout: 18), app.debugDescription)
            XCTAssertEqual(cue.label, checksSize ? "SIZE SAMPLE" : "Original primary glyphs")
            let pause = nativeTransport(in: app, paused: false).firstMatch
            let resume = nativeTransport(in: app, paused: true).firstMatch
            PlaybackChromeUITests.tapNativeTransport(pause, until: resume, in: app)
            XCTAssertTrue(resume.isHittable, app.debugDescription)
            let ink = try measureIPhoneCaptionFill(cue, in: app, as: expected, background: expectedBackground)
            XCTAssertGreaterThan(ink.matching, 100, "Expected real \(expected.rawValue) glyphs, found \(ink).")
            let primaryY = cue.frame.midY
            let captionBottom = cue.frame.maxY
            if checksSize {
                attach(XCUIScreen.main.screenshot(),
                       named: "Stock iPhone size sample glyph height \(ink.glyphHeight)pt, caption bottom \(captionBottom)pt")
            }
            var secondaryGap: CGFloat?
            // The position fixture is a 640 × 360 movie, aspect-fit into portrait.
            let pictureHeight = app.frame.width * 9 / 16
            if checksPosition {
                let secondary = app.staticTexts["playback.secondarySubtitleText"].firstMatch
                XCTAssertTrue(secondary.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertEqual(secondary.label, "Independent secondary cue")
                secondaryGap = cue.frame.minY - secondary.frame.maxY
                XCTAssertGreaterThan(try XCTUnwrap(secondaryGap), 0)
                attach(XCUIScreen.main.screenshot(),
                       named: "Stock iPhone caption position y \(primaryY), picture height \(pictureHeight), secondary gap \(secondaryGap ?? 0)")
            }

            await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true)
            let deadline = ContinuousClock.now + .seconds(12)
            var events = try await receipt()
            while !events.contains(where: { $0.event == "stop" && $0.status == 204 }), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                events = try await receipt()
            }
            let starts = events.filter { $0.event == "start" }
            let stops = events.filter { $0.event == "stop" }
            XCTAssertEqual(starts.count, 1)
            XCTAssertEqual(stops.count, 1)
            let start = try XCTUnwrap(starts.first)
            let stop = try XCTUnwrap(stops.first)
            XCTAssertNotNil(start.session)
            XCTAssertEqual(start.session, stop.session)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.status, 204)
            XCTAssertEqual(stop.status, 204)
            XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, 8, accuracy: 0.8)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(stop.ticks), 155_000_000)
            func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
            XCTAssertTrue(events.filter { ["start", "progress", "stop", "edl", "subtitle"].contains($0.event) }.allSatisfy {
                $0.item == item && $0.source.map(normalized) == normalized(source)
                    && $0.captionViewer == expectedViewer && $0.authorized
            })
            let reads = events.filter { $0.event == "subtitle" }
            let expectedReads = checksPosition ? [tracks.primary, tracks.secondary] : [tracks.primary]
            XCTAssertEqual(reads.compactMap(\.subtitleIndex).sorted(), expectedReads.sorted())
            XCTAssertTrue(reads.allSatisfy { $0.status == 200 })
            XCTAssertEqual(events.filter { $0.event == "edl" && $0.status == 200 }.count, 1)
            XCTAssertFalse(events.contains { $0.event == "hls" || $0.event == "encoderRelease" })
            return (primaryY, secondaryGap, pictureHeight, ink.glyphHeight, captionBottom)
        }

        func relaunch(as name: String) {
            app.terminate()
            app.launch()
            let saved = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            tap(saved)
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
        }

        func chooseOutput(_ name: String) {
            let control = app.buttons["captions.profile"].firstMatch
            for _ in 0..<3 where !control.isHittable { app.swipeDown(velocity: .slow) }
            choose(name, from: control)
        }
        func enableSeparateHDR() {
            for _ in 0..<3 where !separate.isHittable { app.swipeDown(velocity: .slow) }
            XCTAssertEqual(separate.value as? String, "0")
            let toggle = separate.switches.firstMatch
            if toggle.exists { tap(toggle) }
            else { separate.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
            XCTAssertEqual(separate.value as? String, "1")
        }

        openAppearance()
        if checksSize {
            func showSize() {
                for _ in 0..<4 where !size.isHittable { app.swipeUp(velocity: .slow) }
            }
            showSize()
            assertChoice("20", in: size, message: "An unsaved SDR slot has the pinned size of 20.")
            choose("Yellow", from: fill)
            choose("Red", from: background)
            choosePosition("12%")
            let standard = try await playAndVerifyFill(.yellow, viewer: viewer, background: .red)

            relaunch(as: username)
            openAppearance()
            showSize()
            choose("26", from: size)
            let larger = try await playAndVerifyFill(.yellow, viewer: viewer, background: .red)

            // The pinned renderer scales the nominal font against its safe-area viewport.
            // The full app frame brackets that viewport on this portrait simulator.
            let referenceFont = app.frame.height * 0.85 / 1080 * 55 * 20 / 24
            let minimumGlyphHeight = UIFont.systemFont(ofSize: referenceFont).capHeight - 1
            XCTAssertGreaterThan(standard.glyphHeight, minimumGlyphHeight,
                                 "The authored capital glyphs should use the pinned viewport scale.")
            XCTAssertGreaterThan(larger.glyphHeight, standard.glyphHeight * 1.2)
            XCTAssertLessThan(larger.glyphHeight, standard.glyphHeight * 1.4)
            XCTAssertEqual(larger.captionBottom, standard.captionBottom, accuracy: 2,
                           "Changing text size keeps the selected picture-relative caption baseline.")

            switchToPeer()
            openAppearance()
            showSize()
            assertChoice("20", in: size, message: "A separate viewer starts at the pinned size of 20.")
            let peerSize = try await playAndVerifyFill(.white, viewer: peerID)
            XCTAssertEqual(peerSize.glyphHeight, standard.glyphHeight, accuracy: 2)

            relaunch(as: username)
            openAppearance()
            showSize()
            assertChoice("26", in: size, message: "The first viewer's size persists across relaunch.")
            enableSeparateHDR()
            chooseOutput("HDR")
            showSize()
            assertChoice("20", in: size, message: "A new HDR slot starts at 20 independently.")
            choose("22", from: size)
            chooseOutput("Standard")
            showSize()
            assertChoice("26", in: size, message: "Editing HDR preserves SDR size.")
            assertChoice("12%", in: position, message: "Changing size preserves the picture-relative position.")
            return
        }
        if checksPosition {
            choose("Yellow", from: fill)
            choose("Red", from: background)
            for _ in 0..<4 where !position.isHittable { app.swipeUp(velocity: .slow) }
            let initial = position.value as? String
            choosePosition("0%")
            let original = try await playAndVerifyFill(.yellow, viewer: viewer, background: .red)

            relaunch(as: username)
            openAppearance()
            assertChoice("0%", in: position, message: "The first picture position survives relaunch.")
            choosePosition("24%")
            let raised = try await playAndVerifyFill(.yellow, viewer: viewer, background: .red)
            XCTAssertEqual(original.primaryY - raised.primaryY, original.pictureHeight * 0.24, accuracy: 6,
                           "The primary glyphs must move by 24% of the letterboxed picture height.")
            XCTAssertEqual(try XCTUnwrap(raised.secondaryGap), try XCTUnwrap(original.secondaryGap), accuracy: 2,
                           "The visible secondary cue keeps its spacing from the primary.")
            XCTAssertEqual(initial, "4%", "An unsaved SDR slot should start at the pinned four-percent position.")

            switchToPeer()
            openAppearance()
            assertChoice("4%", in: position, message: "The other stock viewer starts at their own four-percent position.")
            assertChoice("Transparent", in: background, message: "The other stock viewer retains their own backing.")
            let peerPosition = try await playAndVerifyFill(.white, viewer: peerID)
            XCTAssertEqual(original.primaryY - peerPosition.primaryY, original.pictureHeight * 0.04, accuracy: 6)

            relaunch(as: username)
            openAppearance()
            assertChoice("24%", in: position, message: "The first viewer's position survives the profile switch.")
            enableSeparateHDR()
            chooseOutput("HDR")
            for _ in 0..<4 where !position.isHittable { app.swipeUp(velocity: .slow) }
            assertChoice("4%", in: position, message: "A new HDR slot starts at four percent independently.")
            choosePosition("2%")
            chooseOutput("Standard")
            for _ in 0..<4 where !position.isHittable { app.swipeUp(velocity: .slow) }
            assertChoice("24%", in: position, message: "Editing HDR does not move the SDR position.")
            return
        }
        assertChoice("White", in: fill, message: "A fresh ordinary Jellyfin viewer starts with white SDR text.")
        choose("Yellow", from: fill)
        if checksBackground {
            try await playAndVerifyFill(.yellow, viewer: viewer, background: .transparent)
            relaunch(as: username)
            openAppearance()
            assertChoice("Transparent", in: background, message: "A new SDR slot starts with the reference's Transparent background.")
            choose("Red", from: background)
        }
        try await playAndVerifyFill(.yellow, viewer: viewer, background: checksBackground ? .red : nil)

        switchToPeer()
        openAppearance()
        assertChoice("White", in: fill, message: "The second ordinary Jellyfin viewer must not inherit the first viewer's yellow.")
        if checksBackground {
            assertChoice("Transparent", in: background, message: "The second viewer starts without the first viewer's red background.")
            try await playAndVerifyFill(.white, viewer: peerID, background: .transparent)
        } else {
            choose("Cyan", from: fill)
            try await playAndVerifyFill(.cyan, viewer: peerID)
        }

        relaunch(as: username)
        openAppearance()
        assertChoice("Yellow", in: fill, message: "The first viewer's separate choice should survive relaunch.")
        enableSeparateHDR()
        chooseOutput("HDR")
        assertChoice("Gray", in: fill, message: "A new HDR profile has its own default.")
        if checksBackground {
            assertChoice("Transparent", in: background, message: "A new HDR slot has its own Transparent background.")
            choose("Green", from: background)
        } else {
            choose("Green", from: fill)
        }
        chooseOutput("Standard")
        assertChoice("Yellow", in: fill, message: "Editing HDR must not change SDR fill.")
        if checksBackground {
            assertChoice("Red", in: background, message: "Editing HDR must not change the saved SDR background.")
        }
        try await playAndVerifyFill(.yellow, viewer: viewer, background: checksBackground ? .red : nil)
    }

    private enum IPhoneCaptionFillColor: String { case yellow, white, cyan, green, magenta }
    private enum IPhoneCaptionBackground: String { case red, transparent }

    @MainActor
    private func measureIPhoneCaptionFill(_ cue: XCUIElement, in app: XCUIApplication,
                                          as expected: IPhoneCaptionFillColor,
                                          background: IPhoneCaptionBackground?) throws
        -> (matching: Int, other: Int, glyphHeight: CGFloat, glyphCenterY: CGFloat) {
        let screenshot = XCUIScreen.main.screenshot()
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let frame = cue.frame.offsetBy(dx: -app.frame.minX, dy: -app.frame.minY)
        let x = CGFloat(image.width) / app.frame.width
        let y = CGFloat(image.height) / app.frame.height
        let area = CGRect(x: frame.minX*x, y: frame.minY*y, width: frame.width*x, height: frame.height*y).integral
        let crop = try XCTUnwrap(image.cropping(to: area), "The original selected-edition glyphs must be visible in the picture.")
        var pixels = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height,
                                          bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
            return true
        }
        XCTAssertTrue(drawn)
        var counts: [IPhoneCaptionFillColor: Int] = [:]
        var redBacking = 0
        var navyPicture = 0
        var firstGlyphRow = crop.height
        var lastGlyphRow = -1
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = pixels[index], g = pixels[index + 1], b = pixels[index + 2]
            let ink: IPhoneCaptionFillColor?
            if r > 180 && g > 155 && b < 90 { ink = .yellow }
            else if r > 190 && g > 190 && b > 190 { ink = .white }
            else if r < 90 && g > 155 && b > 170 { ink = .cyan }
            else if r < 90 && g > 165 && b < 120 { ink = .green }
            else if r > 160 && g < 100 && b > 160 { ink = .magenta }
            else { ink = nil }
            if let ink {
                counts[ink, default: 0] += 1
                if ink == expected {
                    let row = index / (4 * crop.width)
                    firstGlyphRow = min(firstGlyphRow, row)
                    lastGlyphRow = max(lastGlyphRow, row)
                }
            }
            if r > 180 && g < 85 && b < 85 { redBacking += 1 }
            if r < 38 && g < 38 && b > 70 && b < 165 { navyPicture += 1 }
        }
        let matching = counts[expected, default: 0]
        let other = counts.filter { $0.key != expected }.values.reduce(0, +)
        let name = "Stock iPhone \(expected.rawValue) caption fill \(matching) glyph pixels, \(other) other."
        if let background {
            attach(screenshot, named: name + " \(background.rawValue) background, red \(redBacking), navy \(navyPicture).")
            switch background {
            case .red:
                XCTAssertGreaterThan(redBacking, 1_000, "The named red background should be visible around the separate original glyphs.")
            case .transparent:
                XCTAssertGreaterThan(navyPicture, 1_000, "The portrait navy picture should show through a fresh Transparent background.")
                XCTAssertLessThan(redBacking, 20, "A different viewer's red backing must be absent.")
            }
        } else {
            attach(screenshot, named: name)
        }
        XCTAssertLessThan(other, matching / 3, "The other viewers' previous fill must not be visible in this glyph crop.")
        let glyphHeight = CGFloat(max(0, lastGlyphRow - firstGlyphRow + 1)) / y
        let inkMidpoint = matching > 0 ? CGFloat(firstGlyphRow + lastGlyphRow) / 2 : area.height / 2
        let glyphCenterY = app.frame.minY + (area.minY + inkMidpoint) / y
        return (matching, other, glyphHeight, glyphCenterY)
    }

    @MainActor
    func testStockJellyfinIPhoneSecondaryDelayUsesThePausedCueRuler() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let supplied = fixture["MOONFIN_IPHONE_SECONDARY_TIMING"], !supplied.isEmpty,
              let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"], let item = fixture["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = fixture["MOONFIN_TV_PLAYBACK_INFO_SOURCE"], let edition = fixture["MOONFIN_TV_PLAYBACK_INFO_CUT"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone secondary timing fixture.")
        }
        struct Tracks: Decodable {
            let primary: Int
            let primaryName: String
            let secondary: Int
            let secondaryName: String
        }
        let tracks = try JSONDecoder().decode(Tracks.self, from: Data(supplied.utf8))
        continueAfterFailure = false

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)

        let title = "Playback Diagnostics Fixture"
        openStockResultFromSearch(title, item: item, in: app)
        let version = app.buttons["detail.version"].firstMatch
        for _ in 0..<4 where !version.isHittable { app.swipeUp() }
        func tap(_ control: XCUIElement) {
            XCTAssertTrue(control.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue(control.isHittable, app.debugDescription)
            control.tap()
        }
        tap(version)
        tap(app.buttons[edition].firstMatch)
        let selection = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", edition, edition),
            object: version)
        XCTAssertEqual(XCTWaiter.wait(for: [selection], timeout: 6), .completed)
        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<5 where !play.isHittable { app.swipeDown() }

        func reports() async throws -> [SubtitleReport] {
            try await stockSubtitleReports(address: address, key: key)
        }
        func waitForReport(file: StaticString = #filePath, line: UInt = #line,
                           matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
            let deadline = ContinuousClock.now + .seconds(10)
            repeat {
                if let event = try await reports().first(where: predicate) { return event }
                try await Task.sleep(for: .milliseconds(120))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as SubtitleReport?, "The expected stock Jellyfin receipt did not arrive.", file: file, line: line)
        }
        openPlayback(in: app)
        let start = try await waitForReport { $0.event == "start" && $0.status == 204 }
        let session = try XCTUnwrap(start.session)
        func isCurrent(_ event: SubtitleReport) -> Bool {
            event.item == item && event.source == source && event.session == session && event.authorized
        }
        XCTAssertTrue(isCurrent(start))
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, 8, accuracy: 0.8)

        let pause = nativeTransport(in: app, paused: false).firstMatch
        let playControl = nativeTransport(in: app, paused: true).firstMatch
        PlaybackChromeUITests.tapNativeTransport(pause, until: playControl, in: app)
        XCTAssertTrue(playControl.isHittable, app.debugDescription)
        let held = try await waitForReport { $0.event == "progress" && $0.paused == true && isCurrent($0) }
        let originalTicks = try XCTUnwrap(held.ticks)
        let originalIndex = Int(floor((Double(originalTicks) / 10_000 - 8_017) / 100))
        XCTAssertGreaterThan(originalIndex, 2)

        let primary = app.staticTexts["playback.subtitleText"].firstMatch
        let secondary = app.staticTexts["playback.secondarySubtitleText"].firstMatch
        let captions = app.buttons["playback.externalSubtitles"].firstMatch
        let primaryPrefix = "playback.primarySubtitleDelay"
        let secondaryPrefix = "playback.secondarySubtitleDelay"
        func openCaptions() {
            if !captions.isHittable { tapPicture(in: app) }
            tap(captions)
        }
        func openSecondaryMenu() {
            openCaptions()
            tap(app.buttons["playback.secondarySubtitle"].firstMatch)
        }
        func pickTrack(_ name: String) {
            let row = app.buttons[name].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
            for _ in 0..<3 where row.isHittable {
                row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                if row.waitForNonExistence(timeout: 2) { break }
            }
            XCTAssertFalse(row.exists, "The chosen native menu row should close.")
        }
        func cue(_ name: String, index: Int) -> String {
            "\(name) cue \(String(format: "%03d", index))"
        }
        func assertCue(_ element: XCUIElement, _ label: String) {
            XCTAssertTrue(element.wait(for: \.label, toEqual: label, timeout: 8), app.debugDescription)
        }
        func rulerValue(_ prefix: String) -> XCUIElement {
            app.descendants(matching: .any)["\(prefix).timeline"].firstMatch
        }
        func waitForRuler(_ prefix: String, cue: String) {
            let ruler = rulerValue(prefix)
            let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", cue), object: ruler)
            XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 6), .completed, app.debugDescription)
        }
        func assertDelay(_ prefix: String, label: String) {
            XCTAssertTrue(app.staticTexts["\(prefix).value"].firstMatch.wait(for: \.label, toEqual: label, timeout: 6),
                          app.debugDescription)
        }
        func openSecondaryDelay() {
            openSecondaryMenu()
            let delay = app.buttons["Subtitle Delay"].firstMatch
            XCTAssertTrue(delay.waitForExistence(timeout: 5),
                          "The iPhone secondary picker must open the native timing ruler. \(app.debugDescription)")
            tap(delay)
        }
        func dismissDelay(_ prefix: String) {
            tap(app.buttons["\(prefix).done"].firstMatch)
            XCTAssertTrue(captions.wait(for: \.isHittable, toEqual: true, timeout: 6), app.debugDescription)
        }

        openCaptions()
        pickTrack(tracks.primaryName)
        openSecondaryMenu()
        pickTrack(tracks.secondaryName)
        assertCue(primary, cue("Primary", index: originalIndex))
        assertCue(secondary, cue("Secondary", index: originalIndex))

        openCaptions()
        tap(app.buttons["\(primaryPrefix).open"].firstMatch)
        tap(app.buttons["\(primaryPrefix).later"].firstMatch)
        assertDelay(primaryPrefix, label: "+100 ms")
        dismissDelay(primaryPrefix)
        let independentPrimary = cue("Primary", index: originalIndex - 1)
        assertCue(primary, independentPrimary)
        assertCue(secondary, cue("Secondary", index: originalIndex))
        attach(XCUIScreen.main.screenshot(), named: "Paused original primary +100 and secondary zero")

        openSecondaryDelay()
        let cases: [(String?, Int)] = [(nil, 0), ("later", 100), ("earlier", 0), ("earlier", -100), ("reset", 0)]
        for (action, milliseconds) in cases {
            if let action {
                let target = app.buttons["\(secondaryPrefix).\(action)"].firstMatch
                XCTAssertTrue(target.waitForExistence(timeout: 5))
                XCTAssertGreaterThanOrEqual(target.frame.height, 44, "The native timing control must be touch-sized.")
                tap(target)
            }
            let visible = cue("Secondary", index: originalIndex - milliseconds / 100)
            assertDelay(secondaryPrefix, label: (milliseconds > 0 ? "+" : "") + "\(milliseconds) ms")
            waitForRuler(secondaryPrefix, cue: visible)
            assertCue(primary, independentPrimary)
            assertCue(secondary, visible)
            if action == "later" {
                let primaryPixels = try measureIPhoneCaptionFill(primary, in: app, as: .white, background: nil)
                let secondaryPixels = try measureIPhoneCaptionFill(secondary, in: app, as: .white, background: nil)
                XCTAssertGreaterThan(primaryPixels.matching, 100)
                XCTAssertGreaterThan(secondaryPixels.matching, 100)
            }
            attach(XCUIScreen.main.screenshot(), named: "Paused secondary timing \(milliseconds) ms")
        }
        tap(app.buttons["\(secondaryPrefix).later"].firstMatch)
        waitForRuler(secondaryPrefix, cue: cue("Secondary", index: originalIndex - 1))
        dismissDelay(secondaryPrefix)

        openSecondaryMenu()
        pickTrack("Off")
        XCTAssertTrue(secondary.waitForNonExistence(timeout: 6))
        assertCue(primary, independentPrimary)
        openSecondaryMenu()
        tap(app.buttons["Secondary Subtitle Settings"].firstMatch)
        let settings = app.navigationBars["Secondary Subtitle"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        tap(app.buttons["\(secondaryPrefix).open"].firstMatch)
        XCTAssertTrue(settings.waitForNonExistence(timeout: 6), app.debugDescription)
        assertDelay(secondaryPrefix, label: "+100 ms")
        XCTAssertFalse(rulerValue(secondaryPrefix).exists, "Off has no authored cue to preview.")
        tap(app.buttons["\(secondaryPrefix).reset"].firstMatch)
        assertDelay(secondaryPrefix, label: "0 ms")
        dismissDelay(secondaryPrefix)

        openSecondaryMenu()
        pickTrack(tracks.secondaryName)
        assertCue(primary, independentPrimary)
        assertCue(secondary, cue("Secondary", index: originalIndex))
        openCaptions()
        tap(app.buttons["\(primaryPrefix).open"].firstMatch)
        assertDelay(primaryPrefix, label: "+100 ms")
        dismissDelay(primaryPrefix)

        let beforeClose = try await reports()
        XCTAssertEqual(beforeClose.last { $0.event == "progress" }?.ticks, originalTicks)
        XCTAssertEqual(beforeClose.last { $0.event == "progress" }?.paused, true)
        XCTAssertFalse(beforeClose.contains { $0.event == "stop" })
        await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true)
        let stop = try await waitForReport { $0.event == "stop" && $0.status == 204 && isCurrent($0) }
        XCTAssertEqual(stop.ticks, originalTicks)
        let ended = try await reports()
        XCTAssertEqual(ended.filter { $0.event == "start" }.map(\.session), [session])
        XCTAssertEqual(ended.filter { $0.event == "stop" }.map(\.session), [session])
        XCTAssertEqual(ended.filter { $0.event == "negotiate" }.count, 1)
        XCTAssertEqual(ended.filter { $0.event == "edl" && $0.status == 200 }.count, 1)
        let reads = ended.filter { $0.event == "subtitle" }
        XCTAssertEqual(reads.compactMap(\.subtitleIndex).sorted(), [tracks.primary, tracks.secondary, tracks.secondary].sorted())
        XCTAssertTrue(reads.allSatisfy { $0.item == item && $0.source == source && $0.authorized && $0.status == 200 })
        XCTAssertTrue(ended.filter { ["start", "progress", "stop"].contains($0.event) }.allSatisfy(isCurrent))
        XCTAssertFalse(ended.contains { $0.event == "hls" || $0.event == "encoderRelease" })
    }

    @MainActor
    func testStockJellyfinIPhoneSecondarySizeScalesOnlyTheAuthorizedFrenchCue() async throws {
        try await verifyStockJellyfinIPhoneSecondaryAppearance(.size)
    }

    @MainActor
    func testStockJellyfinIPhoneSecondaryFillFollowsTheAuthorizedViewer() async throws {
        try await verifyStockJellyfinIPhoneSecondaryAppearance(.fill)
    }

    @MainActor
    func testStockJellyfinIPhoneSecondarySpacingMovesOnlyTheAuthorizedFrenchCue() async throws {
        try await verifyStockJellyfinIPhoneSecondaryAppearance(.spacing)
    }

    private enum IPhoneSecondaryAppearanceCheck: String {
        case size = "SIZE", fill = "FILL", spacing = "SPACING"

        var title: String {
            switch self {
            case .size: "Subtitle Size"
            case .fill: "Text Fill Color"
            case .spacing: "Vertical Offset"
            }
        }

        var rowID: String {
            switch self {
            case .size: "playback.captions.secondary.size.open"
            case .fill: "playback.captions.secondary.foreground"
            case .spacing: "playback.captions.secondary.offset"
            }
        }

        var savedSelection: String {
            switch self {
            case .size: "+30%"
            case .fill: "Magenta"
            case .spacing: "+4%"
            }
        }
    }

    @MainActor
    private func verifyStockJellyfinIPhoneSecondaryAppearance(_ check: IPhoneSecondaryAppearanceCheck) async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard fixture["MOONFIN_IPHONE_SECONDARY_" + check.rawValue] == "1",
              let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"], let viewer = fixture["MOONFIN_TV_CAPTION_PRIMARY_ID"],
              let peer = fixture["MOONFIN_TV_CAPTION_PEER_NAME"], let peerPassword = fixture["MOONFIN_TV_CAPTION_PEER_PASSWORD"],
              let peerID = fixture["MOONFIN_TV_CAPTION_PEER_ID"], let item = fixture["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = fixture["MOONFIN_TV_PLAYBACK_INFO_SOURCE"], let edition = fixture["MOONFIN_TV_PLAYBACK_INFO_CUT"],
              let textTracks = fixture["MOONFIN_TV_PRIMARY_TEXT_TRACKS"] else {
            throw XCTSkip("Run the corresponding disposable stock Jellyfin iPhone secondary appearance fixture.")
        }
        struct Tracks: Decodable {
            let primary: Int
            let primaryName: String
            let secondary: Int
            let secondaryName: String
        }
        struct Picture {
            let primaryHeight: CGFloat
            let primaryFrame: CGRect
            let secondaryHeight: CGFloat
            let secondaryFrame: CGRect
            let primaryGlyphCenterY: CGFloat
            let secondaryGlyphCenterY: CGFloat
            var gap: CGFloat { primaryFrame.minY - secondaryFrame.maxY }
            var opticalSeparation: CGFloat { primaryGlyphCenterY - secondaryGlyphCenterY }
        }
        let tracks = try JSONDecoder().decode(Tracks.self, from: Data(textTracks.utf8))
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO", "-applyEDL", "YES",
                               "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)

        func tap(_ control: XCUIElement) {
            XCTAssertTrue(control.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue(control.isHittable, app.debugDescription)
            control.tap()
        }
        let captions = app.buttons["playback.externalSubtitles"].firstMatch
        func openCaptions(secondary: Bool = false) {
            if !captions.isHittable { tapPicture(in: app) }
            tap(captions)
            if secondary { tap(app.buttons["playback.secondarySubtitle"].firstMatch) }
        }
        func chooseTrack(_ name: String) {
            let option = app.buttons[name].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5), app.debugDescription)
            for _ in 0..<3 where option.isHittable {
                option.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                if option.waitForNonExistence(timeout: 2) { break }
            }
            XCTAssertFalse(option.exists, "Choosing the exact track must close the native menu.")
        }
        func assertTitle(_ label: String, on button: XCUIElement) {
            let title = NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", label, label)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: title, object: button)], timeout: 6),
                           .completed, app.debugDescription)
        }
        let secondarySettings = app.navigationBars["Secondary Subtitle"]
        let appearanceSettings = app.navigationBars[check.title]
        let appearance = app.buttons[check.rowID].firstMatch
        let sizeValue = app.staticTexts["playback.captions.secondary.size.value"].firstMatch
        let offsetValue = app.staticTexts["playback.captions.secondary.offset.value"].firstMatch
        func openSecondaryAppearance(_ expected: String) {
            openCaptions(secondary: true)
            tap(app.buttons["Secondary Subtitle Settings"].firstMatch)
            XCTAssertTrue(secondarySettings.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue(appearance.waitForExistence(timeout: 6),
                          "The current secondary settings must offer \(check.title). \(app.debugDescription)")
            assertTitle(expected, on: appearance)
            tap(appearance)
            XCTAssertTrue(appearanceSettings.waitForExistence(timeout: 6), app.debugDescription)
            if check == .size {
                XCTAssertTrue(sizeValue.wait(for: \.label, toEqual: expected, timeout: 5), app.debugDescription)
            } else if check == .spacing {
                XCTAssertTrue(offsetValue.wait(for: \.label, toEqual: expected, timeout: 5), app.debugDescription)
            }
        }
        func closeSecondaryAppearance(_ expected: String) {
            tap(appearanceSettings.buttons.firstMatch)
            XCTAssertTrue(secondarySettings.waitForExistence(timeout: 5), app.debugDescription)
            assertTitle(expected, on: appearance)
            tap(app.buttons["Done"].firstMatch)
            XCTAssertTrue(secondarySettings.waitForNonExistence(timeout: 6), app.debugDescription)
        }
        func paletteOption(_ title: String) -> XCUIElement {
            let button = app.buttons[title].firstMatch
            return button.exists ? button : app.staticTexts[title].firstMatch
        }
        func setPrimaryYellow() {
            openStockTab("Settings", in: app)
            let result = app.buttons["settings.search.result.subtitles"].firstMatch
            if !result.isHittable {
                let search = app.searchFields.firstMatch
                tap(search)
                if search.value as? String != "Subtitle Appearance" { search.typeText("Subtitle Appearance") }
            }
            tap(result)
            let settings = app.navigationBars["Subtitle Appearance"]
            XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
            let fill = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Text Fill Color' OR label BEGINSWITH 'Text Color'")).firstMatch
            tap(fill)
            tap(paletteOption("Yellow"))
            assertTitle("Yellow", on: fill)
            tap(settings.buttons.firstMatch)
        }

        func play(viewer expectedViewer: String, preference expected: String, primaryFill: IPhoneCaptionFillColor = .white,
                  editing: Bool = false) async throws -> (initial: Picture, final: Picture) {
            let title = "Playback Diagnostics Fixture"
            openStockResultFromSearch(title, item: item, in: app)
            let version = app.buttons["detail.version"].firstMatch
            for _ in 0..<4 where !version.isHittable { app.swipeUp() }
            tap(version)
            tap(app.buttons[edition].firstMatch)
            assertTitle(edition, on: version)
            let play = app.buttons["detail.play"].firstMatch
            for _ in 0..<5 where !play.isHittable { app.swipeDown() }
            let offset = try await stockSubtitleReports(address: address, key: key).count
            func reports() async throws -> [SubtitleReport] {
                Array(try await stockSubtitleReports(address: address, key: key).dropFirst(offset))
            }
            func waitForReport(_ message: String, matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
                let deadline = ContinuousClock.now + .seconds(10)
                repeat {
                    if let event = try await reports().first(where: predicate) { return event }
                    try await Task.sleep(for: .milliseconds(120))
                } while ContinuousClock.now < deadline
                return try XCTUnwrap(nil as SubtitleReport?, message)
            }
            openPlayback(in: app)
            let start = try await waitForReport("The exact authorized viewer must start playback.") { $0.event == "start" }
            let session = try XCTUnwrap(start.session)
            func isExact(_ event: SubtitleReport) -> Bool {
                func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
                return event.item == item && event.source.map(normalized) == normalized(source)
                    && event.captionViewer == expectedViewer && event.authorized
            }
            XCTAssertTrue(isExact(start))
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.ticks, 80_000_000)
            let pause = nativeTransport(in: app, paused: false).firstMatch
            let resume = nativeTransport(in: app, paused: true).firstMatch
            PlaybackChromeUITests.tapNativeTransport(pause, until: resume, in: app)
            XCTAssertTrue(resume.isHittable, app.debugDescription)
            let held = try await waitForReport("The same source clock must actually pause.") {
                $0.event == "progress" && $0.paused == true && $0.session == session && isExact($0)
            }
            let heldTicks = try XCTUnwrap(held.ticks)
            let english = app.staticTexts["playback.subtitleText"].firstMatch
            let french = app.staticTexts["playback.secondarySubtitleText"].firstMatch
            openCaptions()
            chooseTrack(tracks.primaryName)
            openCaptions(secondary: true)
            chooseTrack(tracks.secondaryName)

            func picture(_ name: String, secondaryFill: IPhoneCaptionFillColor) throws -> Picture {
                XCTAssertTrue(english.wait(for: \.label, toEqual: "ENGLISH CUE", timeout: 8), app.debugDescription)
                XCTAssertTrue(french.wait(for: \.label, toEqual: "FRENCH CUE", timeout: 8), app.debugDescription)
                let primary = try measureIPhoneCaptionFill(english, in: app, as: primaryFill, background: nil)
                let secondary = try measureIPhoneCaptionFill(french, in: app, as: secondaryFill, background: nil)
                XCTAssertGreaterThan(primary.matching, 100)
                XCTAssertGreaterThan(secondary.matching, 100)
                let result = Picture(primaryHeight: primary.glyphHeight, primaryFrame: english.frame,
                                     secondaryHeight: secondary.glyphHeight, secondaryFrame: french.frame,
                                     primaryGlyphCenterY: primary.glyphCenterY, secondaryGlyphCenterY: secondary.glyphCenterY)
                XCTAssertGreaterThan(result.gap, 0)
                let measurement = check == .spacing ? " Optical primary Y \(primary.glyphCenterY) French Y \(secondary.glyphCenterY)" : ""
                attach(XCUIScreen.main.screenshot(),
                       named: "\(name) English \(primary.glyphHeight)pt French \(secondary.glyphHeight)pt\(measurement)")
                return result
            }
            let secondaryFill = IPhoneCaptionFillColor(rawValue: expected.lowercased()) ?? primaryFill
            let original = try picture(editing ? "First viewer default" : "Saved \(expected) output", secondaryFill: secondaryFill)
            openSecondaryAppearance(expected)
            var output = original
            if editing && check == .size {
                let up = app.buttons["playback.captions.secondary.size.increase"].firstMatch
                for step in [10, 20, 30, 40] {
                    tap(up)
                    XCTAssertTrue(sizeValue.wait(for: \.label, toEqual: "+\(step)%", timeout: 5), app.debugDescription)
                }
                closeSecondaryAppearance("+40%")
                let larger = try picture("First viewer plus 40%", secondaryFill: .white)
                XCTAssertGreaterThan(larger.secondaryHeight, original.secondaryHeight * 1.25)
                XCTAssertLessThan(larger.secondaryHeight, original.secondaryHeight * 1.60,
                                  "The short authored cue should remain a single line in portrait.")
                openSecondaryAppearance("+40%")
                tap(app.buttons["playback.captions.secondary.size.decrease"].firstMatch)
                XCTAssertTrue(sizeValue.wait(for: \.label, toEqual: "+30%", timeout: 5), app.debugDescription)
                closeSecondaryAppearance("+30%")
                output = try picture("First viewer plus 30%", secondaryFill: .white)
                XCTAssertGreaterThan(output.secondaryHeight, original.secondaryHeight * 1.15)
                XCTAssertLessThan(output.secondaryHeight, larger.secondaryHeight)
                for sample in [larger, output] {
                    XCTAssertEqual(sample.primaryHeight, original.primaryHeight, accuracy: 1)
                    XCTAssertEqual(sample.primaryFrame.maxY, original.primaryFrame.maxY, accuracy: 1)
                    XCTAssertEqual(sample.secondaryFrame.midX, original.secondaryFrame.midX, accuracy: 1)
                    XCTAssertEqual(sample.gap, original.gap, accuracy: 1)
                }
            } else if editing && check == .spacing {
                let decrease = app.buttons["playback.captions.secondary.offset.decrease"].firstMatch
                let increase = app.buttons["playback.captions.secondary.offset.increase"].firstMatch
                XCTAssertTrue(decrease.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertFalse(decrease.isEnabled, "Default is the lower spacing boundary.")
                for step in [2, 4, 6] {
                    tap(increase)
                    XCTAssertTrue(offsetValue.wait(for: \.label, toEqual: "+\(step)%", timeout: 5), app.debugDescription)
                }
                XCTAssertFalse(increase.isEnabled, "+6% is the upper spacing boundary.")
                closeSecondaryAppearance("+6%")
                let widest = try picture("First viewer plus 6% gap", secondaryFill: .white)
                openSecondaryAppearance("+6%")
                tap(decrease)
                XCTAssertTrue(offsetValue.wait(for: \.label, toEqual: "+4%", timeout: 5), app.debugDescription)
                closeSecondaryAppearance("+4%")
                output = try picture("First viewer plus 4% gap", secondaryFill: .white)
                let widestShift = widest.opticalSeparation - original.opticalSeparation
                let savedShift = output.opticalSeparation - original.opticalSeparation
                // The text overlay uses the safe-area viewport while AVKit's picture fills the screen.
                XCTAssertGreaterThan(widestShift, app.frame.height * 0.045)
                XCTAssertLessThan(widestShift, app.frame.height * 0.065)
                XCTAssertEqual(savedShift, widestShift * 2 / 3, accuracy: 1)
                for sample in [widest, output] {
                    let measuredShift = sample.opticalSeparation - original.opticalSeparation
                    XCTAssertEqual(sample.primaryGlyphCenterY, original.primaryGlyphCenterY, accuracy: 1)
                    XCTAssertEqual(sample.secondaryHeight, original.secondaryHeight, accuracy: 1)
                    XCTAssertEqual(sample.secondaryFrame.midX, original.secondaryFrame.midX, accuracy: 1)
                    XCTAssertEqual(sample.gap - original.gap, measuredShift, accuracy: 1)
                }
            } else if editing {
                for title in ["Default", "White", "Yellow", "Green", "Cyan", "Blue", "Magenta", "Red"] {
                    XCTAssertTrue(paletteOption(title).exists, "Missing named secondary fill \(title).")
                }
                tap(paletteOption("Green"))
                closeSecondaryAppearance("Green")
                let green = try picture("First viewer green secondary", secondaryFill: .green)
                openSecondaryAppearance("Green")
                tap(paletteOption("Default"))
                closeSecondaryAppearance("Default")
                let inherited = try picture("First viewer inherits yellow from primary", secondaryFill: primaryFill)
                openSecondaryAppearance("Default")
                tap(paletteOption("Magenta"))
                closeSecondaryAppearance("Magenta")
                output = try picture("First viewer magenta secondary", secondaryFill: .magenta)
                for sample in [green, inherited, output] {
                    XCTAssertEqual(sample.primaryFrame, original.primaryFrame)
                    XCTAssertEqual(sample.secondaryFrame, original.secondaryFrame)
                }
            } else {
                closeSecondaryAppearance(expected)
            }
            let beforeClose = try await reports()
            XCTAssertEqual(beforeClose.last { $0.event == "progress" }?.ticks, heldTicks)
            XCTAssertFalse(beforeClose.contains { $0.event == "stop" })
            await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true)
            let stop = try await waitForReport("Close must report exactly one accepted original Stop.") {
                $0.event == "stop" && $0.status == 204 && $0.session == session && isExact($0)
            }
            XCTAssertEqual(stop.ticks, heldTicks)
            let events = try await reports()
            XCTAssertEqual(events.filter { $0.event == "negotiate" }.count, 1)
            XCTAssertEqual(events.filter { $0.event == "edl" && $0.status == 200 }.count, 1)
            XCTAssertEqual(events.filter { $0.event == "start" }.map(\.session), [session])
            XCTAssertEqual(events.filter { $0.event == "stop" }.map(\.session), [session])
            let reads = events.filter { $0.event == "subtitle" }
            XCTAssertEqual(reads.compactMap(\.subtitleIndex).sorted(), [tracks.primary, tracks.secondary].sorted())
            XCTAssertTrue(reads.allSatisfy { $0.status == 200 })
            XCTAssertTrue(events.filter { ["start", "progress", "stop", "edl", "subtitle"].contains($0.event) }.allSatisfy(isExact))
            XCTAssertFalse(events.contains { $0.event == "hls" || $0.event == "encoderRelease" })
            return (original, output)
        }

        let firstPrimary: IPhoneCaptionFillColor = check == .fill ? .yellow : .white
        if check == .fill { setPrimaryYellow() }
        let first = try await play(viewer: viewer, preference: "Default", primaryFill: firstPrimary, editing: true)
        openStockTab("Settings", in: app)
        tap(app.buttons["Switch or Add Account"].firstMatch)
        signInToStockJellyfin(in: app, address: address, username: peer, password: peerPassword)
        let second = try await play(viewer: peerID, preference: "Default").final
        XCTAssertEqual(second.primaryHeight, first.final.primaryHeight, accuracy: 1)
        if check == .size { XCTAssertLessThan(second.secondaryHeight, first.final.secondaryHeight) }
        if check == .spacing {
            XCTAssertEqual(second.primaryGlyphCenterY, first.initial.primaryGlyphCenterY, accuracy: 1)
            XCTAssertEqual(second.secondaryGlyphCenterY, first.initial.secondaryGlyphCenterY, accuracy: 1)
        }

        app.terminate()
        app.launch()
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", username)).firstMatch)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
        let reopened = try await play(viewer: viewer, preference: check.savedSelection, primaryFill: firstPrimary).final
        XCTAssertEqual(reopened.primaryHeight, first.final.primaryHeight, accuracy: 1)
        XCTAssertEqual(reopened.secondaryHeight, first.final.secondaryHeight, accuracy: 1)
        XCTAssertEqual(reopened.gap, first.final.gap, accuracy: 1)
        if check == .spacing {
            XCTAssertEqual(reopened.primaryGlyphCenterY, first.final.primaryGlyphCenterY, accuracy: 1)
            XCTAssertEqual(reopened.secondaryGlyphCenterY, first.final.secondaryGlyphCenterY, accuracy: 1)
        }
    }

    // Translates the pinned mobile optional speed button while keeping native transport in service.
    @MainActor
    func testStockJellyfinIPhonePlayerButtonsControlOnlyOptionalSpeed() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let layout = env["MOONFIN_IPHONE_PLAYER_SPEED"], ["standard", "larger"].contains(layout),
              let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let username = env["MOONFIN_BROWSE_SEARCH_USER"],
              let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"], let viewer = env["MOONFIN_TV_CAPTION_PRIMARY_ID"],
              let peer = env["MOONFIN_TV_CAPTION_PEER_NAME"], let peerPassword = env["MOONFIN_TV_CAPTION_PEER_PASSWORD"],
              let peerID = env["MOONFIN_TV_CAPTION_PEER_ID"], let item = env["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = env["MOONFIN_TV_PLAYBACK_INFO_SOURCE"], let edition = env["MOONFIN_TV_PLAYBACK_INFO_CUT"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Speed visibility fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        let standardArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                                 "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO", "-applyEDL", "YES",
                                 "-maximumBitrate", "0", "-playback.skipForwardSeconds", "10"]
        app.launchArguments = standardArguments
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)

        func tapVisible(_ control: XCUIElement) {
            XCTAssertTrue(control.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(control.isHittable, app.debugDescription)
            control.tap()
        }
        func reopen(as name: String, usingLargerType: Bool) {
            app.terminate()
            app.launchArguments = standardArguments + (usingLargerType
                ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : [])
            app.launch()
            tapVisible(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch)
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
        }
        if layout == "larger" { reopen(as: username, usingLargerType: true) }
        let panel = app.navigationBars["Player Buttons"]
        let playback = app.navigationBars["Playback"]
        let toggle = app.switches["settings.playback.playerButtons.speed"].firstMatch
        func openPlayerButtons(throughPlayback: Bool = false) {
            openStockTab("Settings", in: app)
            let result = app.buttons[throughPlayback ? "settings.search.result.playback" : "settings.search.result.player-buttons"].firstMatch
            let query = throughPlayback ? "Playback" : "Player Buttons"
            if !result.isHittable {
                let search = app.searchFields.firstMatch
                tapVisible(search)
                if search.value as? String != query { search.typeText(query) }
            }
            XCTAssertTrue(result.waitForExistence(timeout: 6),
                          "Player Buttons must be searchable for the authorized iPhone Jellyfin viewer. \(app.debugDescription)")
            tapVisible(result)
            if throughPlayback {
                XCTAssertTrue(playback.waitForExistence(timeout: 8), app.debugDescription)
                let row = app.buttons["settings.playback.playerButtons.open"].firstMatch
                for _ in 0..<8 where !row.isHittable { app.swipeUp(velocity: .slow) }
                tapVisible(row)
            }
            XCTAssertTrue(panel.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(toggle.isHittable, app.debugDescription)
            XCTAssertEqual(app.switches["settings.playback.playerButtons.info"].firstMatch.value as? String, "1")
        }
        func assertToggle(_ shown: Bool) {
            let state = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", shown ? "1" : "0"), object: toggle)
            XCTAssertEqual(XCTWaiter.wait(for: [state], timeout: 5), .completed, app.debugDescription)
        }
        func toggleSpeedVisibility() {
            XCTAssertTrue(toggle.isHittable, app.debugDescription)
            // The native switch occupies the trailing side of the accessibility-sized row.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        }
        func closePlayerButtons() {
            tapVisible(panel.buttons.firstMatch)
            if playback.exists { tapVisible(playback.buttons.firstMatch) }
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8), app.debugDescription)
        }
        openPlayerButtons()
        assertToggle(true)
        toggleSpeedVisibility()
        assertToggle(false)
        attach(XCUIScreen.main.screenshot(), named: "Saved optional Speed hidden in native Player Buttons Settings")
        closePlayerButtons()

        enum Occurrence: Equatable { case hidden, peer, restored }
        let title = "Playback Diagnostics Fixture"
        let speed = app.buttons["playback.speed"].firstMatch
        let pause = nativeTransport(in: app, paused: false).firstMatch
        let resume = nativeTransport(in: app, paused: true).firstMatch
        let playbackInfo = app.buttons["playback.information.open"].firstMatch
        func play(_ occurrence: Occurrence, viewer expectedViewer: String) async throws {
            openStockResultFromSearch(title, item: item, in: app)
            let version = app.buttons["detail.version"].firstMatch
            for _ in 0..<5 where !version.isHittable { app.swipeUp() }
            tapVisible(version)
            tapVisible(app.buttons[edition].firstMatch)
            let selected = NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", edition, edition)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: version)], timeout: 6), .completed)
            let play = app.buttons["detail.play"].firstMatch
            for _ in 0..<5 where !play.isHittable { app.swipeDown() }
            let initialCount = try await stockSubtitleReports(address: address, key: key).count
            func reports() async throws -> [SubtitleReport] {
                Array(try await stockSubtitleReports(address: address, key: key).dropFirst(initialCount))
            }
            func waitFor(_ description: String, after count: Int = 0,
                         matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
                let deadline = ContinuousClock.now + .seconds(19)
                repeat {
                    if let found = try await reports().dropFirst(count).first(where: predicate) { return found }
                    try await Task.sleep(for: .milliseconds(140))
                } while ContinuousClock.now < deadline
                return try XCTUnwrap(nil as SubtitleReport?, description)
            }
            func isExact(_ event: SubtitleReport) -> Bool {
                func normalized(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
                return event.item == item && event.source.map(normalized) == normalized(source)
                    && event.authorized && event.captionViewer == expectedViewer
            }

            openPlayback(in: app)
            let start = try await waitFor("Start the selected authenticated edition.") { $0.event == "start" && isExact($0) }
            let session = try XCTUnwrap(start.session)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.ticks, 80_000_000)
            func currentProgress(_ event: SubtitleReport) -> Bool {
                event.event == "progress" && event.session == session && isExact(event)
            }
            func pauseNative() async throws -> SubtitleReport {
                let count = try await reports().count
                PlaybackChromeUITests.tapNativeTransport(pause, until: resume, in: app)
                XCTAssertTrue(resume.isHittable, app.debugDescription)
                return try await waitFor("The native transport pauses the same source.", after: count) {
                    currentProgress($0) && $0.paused == true
                }
            }
            func measureRate(_ expected: Double) async throws -> SubtitleReport {
                let count = try await reports().count
                PlaybackChromeUITests.tapNativeTransport(resume, until: pause, in: app)
                XCTAssertTrue(pause.isHittable, app.debugDescription)
                let first = try await waitFor("Resume emits a moving source-clock sample.", after: count) {
                    currentProgress($0) && $0.paused == false
                }
                let firstWall = try XCTUnwrap(first.observedAt)
                let firstTicks = try XCTUnwrap(first.ticks)
                let later = try await waitFor("Playback emits a later moving sample on the same original stream.", after: count) {
                    currentProgress($0) && $0.paused == false && ($0.observedAt ?? 0) - firstWall >= 7
                }
                let elapsed = try XCTUnwrap(later.observedAt) - firstWall
                let measured = Double(try XCTUnwrap(later.ticks) - firstTicks) / 10_000_000 / elapsed
                XCTAssertEqual(measured, expected, accuracy: 0.40, "Compare accepted original source ticks with the stock relay's monotonic clock.")
                print("iPhone Player Buttons measured original source rate \(measured) for requested \(expected).")
                return try await pauseNative()
            }
            func showChrome() {
                if !playbackInfo.isHittable { tapPicture(in: app) }
                XCTAssertTrue(playbackInfo.isHittable, app.debugDescription)
            }
            var held = try await pauseNative()
            showChrome()
            if occurrence == .hidden {
                XCTAssertFalse(speed.exists, "The phone accessory is absent while native transport and Playback Info are available.")
                let center = resume.frame
                let forward = app.buttons.allElementsBoundByIndex.filter { button in
                    button.isHittable && abs(button.frame.midY - center.midY) < 4 && button.frame.midX > center.maxX
                }
                XCTAssertEqual(forward.count, 1, app.debugDescription)
                attach(XCUIScreen.main.screenshot(), named: "Hidden optional Speed with native Play and seek")
                let beforeSeek = try XCTUnwrap(held.ticks)
                let count = try await reports().count
                tapVisible(try XCTUnwrap(forward.first))
                let seek = try await waitFor("Native forward seeking leaves Speed hidden on the paused original source.", after: count) {
                    currentProgress($0) && $0.paused == true && ($0.ticks ?? 0) > beforeSeek + 80_000_000
                }
                let step = Double(try XCTUnwrap(seek.ticks) - beforeSeek) / 10_000_000
                XCTAssertEqual(step, 10, accuracy: 0.4)
                held = try await measureRate(1)
            } else {
                XCTAssertTrue(speed.waitForExistence(timeout: 6) && speed.isHittable, app.debugDescription)
                XCTAssertEqual(speed.value as? String, "1×")
                attach(XCUIScreen.main.screenshot(), named: occurrence == .peer ? "Independent viewer keeps optional Speed" : "Restored optional Speed with native controls")
                if occurrence == .restored {
                    func selectRate(_ title: String) {
                        showChrome()
                        tapVisible(speed)
                        let option = app.buttons[title].firstMatch
                        XCTAssertTrue(option.waitForExistence(timeout: 6), app.debugDescription)
                        let collection = app.collectionViews.containing(NSPredicate(format: "label == %@", title)).firstMatch
                        for _ in 0..<4 where !option.isHittable {
                            XCTAssertTrue(collection.exists, app.debugDescription)
                            let upper = collection.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.16))
                            let lower = collection.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48))
                            if option.frame.midY > collection.frame.midY {
                                lower.press(forDuration: 0.03, thenDragTo: upper)
                            } else {
                                upper.press(forDuration: 0.03, thenDragTo: lower)
                            }
                        }
                        tapVisible(option)
                        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", title), object: speed)
                        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed, app.debugDescription)
                    }
                    selectRate("2×")
                    attach(XCUIScreen.main.screenshot(), named: "Restored Speed selected at 2x on the original source")
                    held = try await measureRate(2)
                    selectRate("1×")
                    held = try await measureRate(1)
                }
            }
            let beforeClose = try await reports()
            XCTAssertFalse(beforeClose.contains { $0.event == "stop" })
            await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true, scrollsToReturnedTitle: true)
            let stop = try await waitFor("Native Close accepts a single Stop for this exact source and session.") {
                $0.event == "stop" && $0.status == 204 && $0.session == session && isExact($0)
            }
            XCTAssertEqual(stop.ticks, held.ticks)
            let all = try await reports()
            XCTAssertEqual(all.filter { $0.event == "negotiate" }.count, 1)
            XCTAssertEqual(all.filter { $0.event == "edl" && $0.status == 200 }.count, 1)
            XCTAssertEqual(all.filter { $0.event == "start" }.map(\.session), [session])
            XCTAssertEqual(all.filter { $0.event == "stop" }.map(\.session), [session])
            XCTAssertTrue(all.filter { ["start", "progress", "stop", "edl"].contains($0.event) }.allSatisfy(isExact))
            XCTAssertFalse(all.contains { $0.event == "hls" || $0.event == "encoderRelease" })
        }

        try await play(.hidden, viewer: viewer)
        if layout == "larger" { reopen(as: username, usingLargerType: false) }
        openStockTab("Settings", in: app)
        let changeAccount = app.buttons["Switch or Add Account"].firstMatch
        for _ in 0..<5 where !changeAccount.isHittable { app.swipeDown() }
        tapVisible(changeAccount)
        signInToStockJellyfin(in: app, address: address, username: peer, password: peerPassword)
        if layout == "larger" { reopen(as: peer, usingLargerType: true) }
        openPlayerButtons(throughPlayback: true)
        assertToggle(true)
        closePlayerButtons()
        try await play(.peer, viewer: peerID)

        reopen(as: username, usingLargerType: layout == "larger")
        openPlayerButtons(throughPlayback: true)
        assertToggle(false)
        toggleSpeedVisibility()
        assertToggle(true)
        closePlayerButtons()
        try await play(.restored, viewer: viewer)
    }

    @MainActor
    func testStockJellyfinIPhonePlayerButtonsControlOnlyOptionalInformation() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let layout = env["MOONFIN_IPHONE_PLAYER_INFO"], ["standard", "larger"].contains(layout),
              let mode = env["MOONFIN_TV_PLAYBACK_INFO_MODE"], ["direct", "remux"].contains(mode),
              let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let username = env["MOONFIN_BROWSE_SEARCH_USER"],
              let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"], let viewer = env["MOONFIN_TV_CAPTION_PRIMARY_ID"],
              let peer = env["MOONFIN_TV_CAPTION_PEER_NAME"], let peerPassword = env["MOONFIN_TV_CAPTION_PEER_PASSWORD"],
              let peerID = env["MOONFIN_TV_CAPTION_PEER_ID"], let item = env["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = env["MOONFIN_TV_PLAYBACK_INFO_SOURCE"], let edition = env["MOONFIN_TV_PLAYBACK_INFO_CUT"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Playback Information visibility fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        let standardArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                                 "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO", "-applyEDL", "YES",
                                 "-maximumBitrate", "0", "-playback.skipForwardSeconds", "10"]
        app.launchArguments = standardArguments
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)

        let larger = layout == "larger"
        func tapVisible(_ control: XCUIElement) {
            XCTAssertTrue(control.waitForExistence(timeout: 8) && control.isHittable, app.debugDescription)
            control.tap()
        }
        func reopen(as name: String, usingLargerType: Bool) {
            app.terminate()
            app.launchArguments = standardArguments + (usingLargerType
                ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] : [])
            app.launch()
            tapVisible(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch)
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
        }
        if larger { reopen(as: username, usingLargerType: true) }

        let panel = app.navigationBars["Player Buttons"]
        let toggle = app.switches["settings.playback.playerButtons.info"].firstMatch
        func checkSetting(isShown: Bool, changeTo desired: Bool? = nil, search query: String = "Player Buttons") {
            openStockTab("Settings", in: app)
            let search = app.searchFields.firstMatch
            tapVisible(search)
            if search.value as? String != query { search.typeText(query) }
            tapVisible(app.buttons["settings.search.result.player-buttons"].firstMatch)
            XCTAssertTrue(panel.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(toggle.waitForExistence(timeout: 5),
                          "The native iPhone Player Buttons screen must offer Playback Information. \(app.debugDescription)")
            XCTAssertEqual(toggle.value as? String, isShown ? "1" : "0")
            XCTAssertEqual(app.switches["settings.playback.playerButtons.speed"].firstMatch.value as? String, "1")
            if let desired {
                XCTAssertTrue(toggle.isHittable, app.debugDescription)
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
                let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", desired ? "1" : "0"),
                                                      object: toggle)
                XCTAssertEqual(XCTWaiter.wait(for: [value], timeout: 5), .completed, app.debugDescription)
            }
            tapVisible(panel.buttons.firstMatch)
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8), app.debugDescription)
        }
        checkSetting(isShown: true, changeTo: false)

        let title = "Playback Diagnostics Fixture"
        let info = app.buttons["playback.information.open"].firstMatch
        let speed = app.buttons["playback.speed"].firstMatch
        let pause = nativeTransport(in: app, paused: false).firstMatch
        let resume = nativeTransport(in: app, paused: true).firstMatch
        func play(showingInfo: Bool, viewer expectedViewer: String) async throws {
            openStockResultFromSearch(title, item: item, in: app)
            if !edition.isEmpty {
                let version = app.buttons["detail.version"].firstMatch
                for _ in 0..<5 where !version.isHittable { app.swipeUp() }
                tapVisible(version)
                tapVisible(app.buttons[edition].firstMatch)
                let selected = NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", edition, edition)
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: version)], timeout: 6),
                               .completed)
            }
            let playButton = app.buttons["detail.play"].firstMatch
            for _ in 0..<5 where !playButton.isHittable { app.swipeDown() }
            let initialCount = try await stockSubtitleReports(address: address, key: key).count
            func reports() async throws -> [SubtitleReport] {
                Array(try await stockSubtitleReports(address: address, key: key).dropFirst(initialCount))
            }
            func waitFor(_ description: String, after count: Int = 0,
                         matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
                let deadline = ContinuousClock.now + .seconds(19)
                repeat {
                    if let found = try await reports().dropFirst(count).first(where: predicate) { return found }
                    try await Task.sleep(for: .milliseconds(140))
                } while ContinuousClock.now < deadline
                return try XCTUnwrap(nil as SubtitleReport?, description)
            }
            func isExact(_ event: SubtitleReport) -> Bool {
                func normalized(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
                return normalized(event.item) == normalized(item) && event.source.map(normalized) == normalized(source)
                    && event.authorized && event.captionViewer == expectedViewer
            }

            tapVisible(playButton)
            let start = try await waitFor("Start the exact selected authorized edition.") { $0.event == "start" && isExact($0) }
            let session = try XCTUnwrap(start.session)
            if mode == "direct" {
                XCTAssertEqual(start.method, "DirectPlay")
                XCTAssertEqual(start.ticks, 80_000_000)
            }
            func pausedProgress(_ event: SubtitleReport) -> Bool {
                event.event == "progress" && event.session == session && isExact(event) && event.paused == true
            }
            let beforePause = try await reports().count
            PlaybackChromeUITests.tapNativeTransport(pause, until: resume, in: app)
            XCTAssertTrue(resume.isHittable, app.debugDescription)
            var held = try await waitFor("Native pause retains the original source and play session.", after: beforePause,
                                         matching: pausedProgress)
            if !speed.isHittable { tapPicture(in: app) }
            XCTAssertTrue(speed.isHittable, app.debugDescription)
            XCTAssertTrue(app.playerCloseControl.isHittable, app.debugDescription)

            if showingInfo {
                tapVisible(info)
                let infoBar = app.navigationBars["Playback Info"]
                XCTAssertTrue(infoBar.waitForExistence(timeout: 8), app.debugDescription)
                let rows = app.descendants(matching: .any)
                let method = rows["playback.information.method"].firstMatch
                XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertEqual(method.value as? String, mode == "direct" ? "Direct Play" : "Server Stream")
                attach(XCUIScreen.main.screenshot(), named: "Visible iPhone Player Buttons Playback Information \(mode)")
                func diagnosticValue(_ identifier: String) throws -> String {
                    let row = rows["playback.information." + identifier].firstMatch
                    let window = app.windows.firstMatch
                    let lower = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                    let upper = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48))
                    for _ in 0..<8 where !row.exists { lower.press(forDuration: 0.05, thenDragTo: upper) }
                    XCTAssertTrue(row.exists, "The native Info list must expose \(identifier).")
                    return try XCTUnwrap(row.value as? String)
                }
                let container = try diagnosticValue("container")
                XCTAssertTrue((mode == "direct" ? ["MP4", "MOV"] : ["MKV", "MATROSKA"]).contains(container))
                XCTAssertEqual(try diagnosticValue("videoCodec"), "H.264")
                XCTAssertEqual(try diagnosticValue("videoResolution"), "640 × 360")
                if mode == "remux" {
                    XCTAssertTrue(try diagnosticValue("outputVideoCodec").contains("H.264"))
                    XCTAssertEqual(rows["playback.information.outputVideoCodec"].firstMatch.label, "Offered Video Codecs")
                }
                XCTAssertFalse(rows["playback.information.observedVideoCodec"].exists)
                tapVisible(infoBar.buttons["Done"].firstMatch)
                XCTAssertTrue(infoBar.waitForNonExistence(timeout: 8), app.debugDescription)
                if !resume.isHittable { tapPicture(in: app) }
                XCTAssertTrue(resume.isHittable, app.debugDescription)
            } else {
                XCTAssertFalse(info.exists, "The optional Info accessory is absent while native controls remain accessible.")
                attach(XCUIScreen.main.screenshot(), named: "Hidden iPhone optional Playback Information with native controls")
                if mode == "direct" {
                    let center = resume.frame
                    let forward = app.buttons.allElementsBoundByIndex.filter { button in
                        button.isHittable && abs(button.frame.midY - center.midY) < 4 && button.frame.midX > center.maxX
                    }
                    XCTAssertEqual(forward.count, 1, app.debugDescription)
                    let beforeSeekTicks = try XCTUnwrap(held.ticks)
                    let beforeSeek = try await reports().count
                    tapVisible(try XCTUnwrap(forward.first))
                    held = try await waitFor("Native skip retains the paused original source with Info hidden.", after: beforeSeek) {
                        pausedProgress($0) && ($0.ticks ?? 0) > beforeSeekTicks + 80_000_000
                    }
                    let seekTicks = try XCTUnwrap(held.ticks)
                    XCTAssertEqual(Double(seekTicks - beforeSeekTicks) / 10_000_000, 10, accuracy: 0.4)
                    let beforeResume = try await reports().count
                    PlaybackChromeUITests.tapNativeTransport(resume, until: pause, in: app)
                    _ = try await waitFor("Native Play resumes the exact paused original session.", after: beforeResume) {
                        $0.event == "progress" && $0.session == session && isExact($0) && $0.paused == false
                    }
                    let beforeRepause = try await reports().count
                    PlaybackChromeUITests.tapNativeTransport(pause, until: resume, in: app)
                    held = try await waitFor("Native Pause holds the resumed exact original session.", after: beforeRepause,
                                             matching: pausedProgress)
                }
            }

            let beforeClose = try await reports()
            XCTAssertFalse(beforeClose.contains { $0.event == "stop" })
            await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true, scrollsToReturnedTitle: true)
            let stop = try await waitFor("Close accepts one Stop for the exact source and original play session.") {
                $0.event == "stop" && $0.status == 204 && $0.session == session && isExact($0)
            }
            XCTAssertEqual(stop.ticks, held.ticks)
            let all = try await reports()
            XCTAssertEqual(all.filter { $0.event == "negotiate" }.count, 1)
            XCTAssertEqual(all.filter { $0.event == "start" }.map(\.session), [session])
            XCTAssertEqual(all.filter { $0.event == "stop" }.map(\.session), [session])
            XCTAssertTrue(all.filter { ["start", "progress", "stop", "edl"].contains($0.event) }.allSatisfy(isExact))
            if mode == "direct" {
                XCTAssertEqual(all.filter { $0.event == "edl" && $0.status == 200 }.count, 1)
                XCTAssertTrue(all.contains { $0.event == "stream" && $0.session == session && $0.status == 206 && isExact($0) })
                XCTAssertFalse(all.contains { $0.event == "hls" || $0.event == "encoderRelease" })
            } else {
                XCTAssertTrue(all.contains { $0.event == "hls" && $0.status == 200 && $0.session == session && isExact($0) })
            }
        }

        try await play(showingInfo: false, viewer: viewer)
        if larger { reopen(as: username, usingLargerType: false) }
        openStockTab("Settings", in: app)
        let changeAccount = app.buttons["Switch or Add Account"].firstMatch
        for _ in 0..<5 where !changeAccount.isHittable { app.swipeDown() }
        tapVisible(changeAccount)
        signInToStockJellyfin(in: app, address: address, username: peer, password: peerPassword)
        if larger { reopen(as: peer, usingLargerType: true) }
        checkSetting(isShown: true, search: "Playback Information")
        try await play(showingInfo: true, viewer: peerID)

        reopen(as: username, usingLargerType: larger)
        checkSetting(isShown: false, changeTo: true)
        try await play(showingInfo: true, viewer: viewer)
    }

    @MainActor
    func testStockJellyfinIPhoneSwitchesHLSAudioOnTheSelectedEdition() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = environment["MOONFIN_BROWSE_SEARCH_KEY"], let username = environment["MOONFIN_BROWSE_SEARCH_USER"],
              let password = environment["MOONFIN_BROWSE_SEARCH_PASSWORD"], let item = environment["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = environment["MOONFIN_TV_PLAYBACK_INFO_SOURCE"], let edition = environment["MOONFIN_TV_PLAYBACK_INFO_CUT"],
              let mode = environment["MOONFIN_IPHONE_JELLYFIN_HLS_AUDIO"], !edition.isEmpty else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone HLS audio fixture.")
        }
        continueAfterFailure = false
        let activeSRT = environment["MOONFIN_IPHONE_JELLYFIN_HLS_SRT"] == "1"
        let activePGS = environment["MOONFIN_IPHONE_JELLYFIN_HLS_PGS"] == "1"
        let manualPick = environment["MOONFIN_IPHONE_HLS_MANUAL_EPISODE"] == "1"
        let autoplay = environment["MOONFIN_IPHONE_HLS_TERMINAL_AUTOPLAY"] == "1"
            || environment["MOONFIN_IPHONE_HLS_CREDITS_AUTOPLAY"] == "1"
        struct Episode: Decodable {
            struct Successor: Decodable {
                let item: String
                let title: String
                let source: String
                let audioIndex: Int?
                let bitmapIndex: Int?
                let sidecar: Receipt.Caption?
                let startTicks: Int64
                let originalEnd: Int64
            }
            let title: String
            let seriesTitle: String
            let series: String
            let season: String
            let sibling: String
            let decoy: String
            let startTicks: Int64
            let next: Successor?
            let creditsStart: Int64?
            let creditsEnd: Int64?
        }
        let episode = try environment["MOONFIN_IPHONE_HLS_AUDIO_EPISODE"].map {
            try JSONDecoder().decode(Episode.self, from: Data($0.utf8))
        }
        let episodeCaption = episode != nil && (activeSRT || activePGS)
        let carriesSRT = activeSRT && episode?.next != nil
        let earlyCredits = episode?.creditsStart != nil
        let timeoutSeconds = earlyCredits ? 15 : 9
        let expectsReplacement = mode == "held" || episode?.next != nil
        struct Receipt: Decodable {
            struct Signal: Decodable {
                let session: String
                let source: String
                let frequency: Int
                let authorized: Bool
            }
            struct Playlist: Decodable {
                let session: String
                let source: String?
                let audioGroups: Int
                let audioIndex: String?
                let subtitleIndex: String?
            }
            struct Caption: Decodable {
                let index: Int
                let text: String
                let name: String
            }
            struct Bitmap: Decodable {
                let index: Int
                let name: String
                let decoyName: String
            }
            let caption: Caption?
            let bitmap: Bitmap?
            let mismatchedCaptions: Int
            let events: [SubtitleReport]
            let signals: [Signal]
            let playlists: [Playlist]
            let audioIndices: [Int]
            let viewerConfigurationWrites: Int
        }
        func receipt(_ action: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + action))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            request.httpMethod = method
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func wait(_ message: String, timeout: Duration = .seconds(21), file: StaticString = #filePath, line: UInt = #line,
                  until condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            var result = try await receipt()
            while !condition(result), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                result = try await receipt()
            }
            XCTAssertTrue(condition(result), message, file: file, line: line)
            return result
        }
        func signal(_ frequency: Int, in result: Receipt, session: String) -> Bool {
            result.signals.contains {
                $0.authorized && $0.session == session && $0.source == source && abs($0.frequency - frequency) <= 35
            }
        }
        func exact(_ report: SubtitleReport, in session: String) -> Bool {
            report.authorized && report.item == item && report.source == source && report.session == session
        }

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "2000000",
                               "-playback.skipForwardSeconds", "10"]
        if episode?.next != nil {
            app.launchArguments += ["-autoplayNextEpisode", autoplay ? "YES" : "NO",
                                    "-playback.nextUpTimeout", autoplay ? String(timeoutSeconds * 1_000) : "0",
                                    "-playback.nextUpDisplay", "extended",
                                    "-replace_skip_outro_with_next_up", earlyCredits ? "YES" : "NO"]
            if autoplay { app.launchArguments += ["-playback.mediaSegmentCountdown", "both"] }
            if earlyCredits { app.launchArguments += ["-siloMediaSegmentActions", "intro:askToSkip,outro:askToSkip"] }
        }
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        let title = episode?.title ?? "HLS Audio Stock Feature"
        if let episode {
            openStockResultFromSearch(episode.seriesTitle, item: episode.series, in: app)
            for id in [episode.season, item] {
                let tile = app.buttons["catalog.item.\(id)"].firstMatch
                XCTAssertTrue(tile.waitForExistence(timeout: 10) && tile.isHittable, app.debugDescription)
                tile.tap()
            }
        } else {
            openStockResultFromSearch(title, item: item, in: app)
        }
        let version = app.buttons["detail.version"].firstMatch
        for _ in 0..<5 where !version.isHittable { app.swipeUp() }
        XCTAssertTrue(version.isHittable)
        version.tap()
        let cut = app.buttons[edition].firstMatch
        XCTAssertTrue(cut.waitForExistence(timeout: 8))
        cut.tap()
        let selectedCut = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", edition, edition),
            object: version)
        XCTAssertEqual(XCTWaiter.wait(for: [selectedCut], timeout: 6), .completed)
        if activeSRT || activePGS || episode?.next != nil {
            let detailsSubtitles = app.buttons["detail.subtitles"].firstMatch
            for _ in 0..<5 where !detailsSubtitles.isHittable { app.swipeUp() }
            XCTAssertTrue(detailsSubtitles.isHittable)
            detailsSubtitles.tap()
            let sheet = app.navigationBars["Subtitle Track"]
            XCTAssertTrue(sheet.waitForExistence(timeout: 6))
            let detailsOff = app.buttons["Off"].firstMatch
            XCTAssertTrue(detailsOff.waitForExistence(timeout: 7) && detailsOff.isHittable)
            detailsOff.tap()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 6))
            XCTAssertEqual(detailsSubtitles.value as? String, "Off")
        }
        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<5 where !play.isHittable { app.swipeDown() }
        openPlayback(in: app)

        let started = try await wait("The selected original MKV must start on authorized stock HLS.") {
            $0.events.contains { $0.event == "start" && $0.item == item && $0.source == source && $0.authorized }
        }
        let first = try XCTUnwrap(started.events.first { $0.event == "start" })
        let original = try XCTUnwrap(first.session)
        XCTAssertTrue(exact(first, in: original))
        XCTAssertEqual(first.status, 204)
        XCTAssertEqual(first.method, "Transcode")
        XCTAssertEqual(first.ticks, episode?.startTicks ?? 40_000_000)
        let playing = try await wait("Decode the original English signal from the actual single-rendition HLS session.") {
            signal(440, in: $0, session: original)
        }
        XCTAssertEqual(playing.audioIndices.count, 2)
        XCTAssertNotEqual(playing.audioIndices[0], playing.audioIndices[1])
        XCTAssertTrue(playing.playlists.contains { $0.session == original && $0.source == source && $0.audioGroups <= 1 })
        XCTAssertTrue(playing.playlists.filter { $0.session == original }.allSatisfy {
            $0.subtitleIndex == "-1" || (!activeSRT && !activePGS && $0.subtitleIndex == nil)
        })

        func waitForVisibleControl(_ control: XCUIElement, message: String) {
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                control.exists && control.isHittable && app.showsPlaybackControl(in: control.frame)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 8), .completed, message)
        }
        func reveal(_ control: XCUIElement, message: String) {
            if !control.exists || !app.showsPlaybackControl(in: control.frame) { tapPicture(in: app) }
            waitForVisibleControl(control, message: message)
        }
        let pause = nativeTransport(in: app, paused: false).firstMatch
        let resume = nativeTransport(in: app, paused: true).firstMatch
        func toggleTransport(from control: XCUIElement, to changed: XCUIElement) {
            if episodeCaption {
                // AVKit can omit the state label during an Episode's HLS startup.
                // Confirm each transport change through the authorized stock session receipt.
                let transport = app.buttons["Play/Pause"].firstMatch
                reveal(transport, message: "The exact Episode must offer visible native Play/Pause.")
                tap(transport.frame, in: app)
            } else {
                PlaybackChromeUITests.tapNativeTransport(control, until: changed, in: app)
            }
        }
        toggleTransport(from: pause, to: resume)
        let paused = try await wait("Native Pause retains the exact original playback.") {
            $0.events.contains { $0.event == "progress" && $0.paused == true && exact($0, in: original) }
        }
        let pausedTicks = try XCTUnwrap(paused.events.last {
            $0.event == "progress" && $0.paused == true && exact($0, in: original)
        }?.ticks)
        let captions = app.buttons["playback.externalSubtitles"].firstMatch
        let caption = activeSRT ? try XCTUnwrap(playing.caption) : nil
        let bitmap = activePGS ? try XCTUnwrap(playing.bitmap) : nil
        let captionIndex = caption?.index ?? bitmap?.index
        func checkCue(_ caption: Receipt.Caption, at stage: String) throws {
            let cue = app.staticTexts["playback.subtitleText"].firstMatch
            XCTAssertTrue(cue.wait(for: \.label, toEqual: caption.text, timeout: 8))
            let glyphs = try measureIPhoneCaptionFill(cue, in: app, as: .white, background: nil)
            XCTAssertGreaterThan(glyphs.matching, 100, "The exact current SRT glyphs must be visible over the video.")
            print("iPhone stock SRT \(stage) showed \(glyphs.matching) white glyph pixels.")
            attach(app.screenshot(), named: "Stock iPhone SRT \(stage)")
        }
        func checkActiveCue(at stage: String) async throws {
            if let caption {
                try checkCue(caption, at: stage)
            } else if bitmap != nil {
                try await assertExternalPGSPixels(.yellow, in: app, stage: stage)
            }
        }
        reveal(captions, message: "Use the native iPhone Subtitles menu on the original HLS session.")
        tap(captions.frame, in: app)
        if let captionName = caption?.name ?? bitmap?.name, let captionIndex {
            XCTAssertLessThan(pausedTicks, 130_000_000, "The original test cue is active before source second 13.")
            let choices = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", captionName))
            let track = choices.firstMatch
            XCTAssertTrue(track.waitForExistence(timeout: 7) && track.isHittable,
                          "The iPhone must offer the exact authorized subtitle for the selected Jellyfin HLS version.")
            if let bitmap {
                XCTAssertEqual(choices.count, 1)
                let forced = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", bitmap.decoyName)).firstMatch
                XCTAssertTrue(forced.exists, "The same-edition forced bitmap must be a separate choice.")
            }
            track.tap()
            try await checkActiveCue(at: "original pause")
            let selected = try await receipt()
            XCTAssertEqual(selected.events.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex), [captionIndex])
            XCTAssertEqual(selected.events.filter { $0.event == "start" }.compactMap(\.session), [original])
            XCTAssertEqual(selected.events.last { $0.event == "progress" && exact($0, in: original) }?.ticks, pausedTicks)
        } else {
            let off = app.buttons["Off"].firstMatch
            XCTAssertTrue(off.waitForExistence(timeout: 7), "Select native Off before switching HLS audio.")
            off.tap()
            reveal(captions, message: "Native subtitle controls must retain Off on the original session.")
            XCTAssertEqual(captions.value as? String, "Off")
        }

        let audio = app.buttons["playback.audioTracks"].firstMatch
        if activePGS {
            reveal(audio, message: "The native Audio menu must expose the indexed HLS audio while the exact embedded PGS is active.")
        } else if activeSRT {
            waitForVisibleControl(audio, message: "The native Audio control must return when the authorized SRT finishes loading.")
        } else {
            reveal(audio, message: "The iPhone must offer the selected Jellyfin edition’s indexed audio on single-rendition HLS.")
        }
        XCTAssertTrue((audio.value as? String)?.contains("English") == true)
        if captionIndex == nil { attach(app.screenshot(), named: "Native stock iPhone HLS English and caption Off") }
        tap(audio.frame, in: app)
        let japanese = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese")).firstMatch
        XCTAssertTrue(japanese.waitForExistence(timeout: 7) && japanese.isHittable)
        japanese.tap()

        if mode != "mismatched-caption" {
            let pending = try await wait("The selected alternate must request Stop for the exact original HLS session.") {
                $0.events.contains { $0.event == "stopPending" && exact($0, in: original) }
            }
            XCTAssertEqual(pending.events.filter { $0.event == "start" }.compactMap(\.session), [original])
            XCTAssertFalse(pending.events.contains { $0.event == "encoderRelease" && $0.session == original })
            XCTAssertEqual(pending.events.first { $0.event == "stopPending" && exact($0, in: original) }?.ticks, pausedTicks)
            XCTAssertTrue(pending.events.contains {
                $0.event == "negotiate" && $0.item == item && $0.source == source && $0.authorized && $0.status == 200
                    && $0.requestedAudioIndex == playing.audioIndices[1] && $0.requestedSubtitleIndex == -1
            })
            if expectsReplacement { try await checkActiveCue(at: "held original Stop") }
        }
        let active: String
        if mode == "mismatched-caption" {
            let discarded = try await wait("Discard the candidate with the other edition's subtitle descriptor.") {
                $0.mismatchedCaptions == 1 && $0.events.contains {
                    $0.event == "encoderRelease" && $0.session != original && $0.status == 204 && $0.authorized
                }
            }
            XCTAssertEqual(discarded.events.filter { $0.event == "start" }.compactMap(\.session), [original])
            XCTAssertFalse(discarded.events.contains { $0.event == "stop" || $0.event == "stopPending" })
            let alert = app.alerts["Audio Track Unavailable"]
            XCTAssertTrue(alert.waitForExistence(timeout: 8))
            alert.buttons["OK"].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
            try await checkActiveCue(at: "rejected mismatched descriptor")
            active = original
        } else if !expectsReplacement {
            let refused = try await wait("The refusal applies to the exact original Stop.") {
                $0.events.contains { $0.event == "stop" && $0.status == 409 && exact($0, in: original) }
            }
            XCTAssertEqual(refused.events.filter { $0.event == "start" }.compactMap(\.session), [original])
            XCTAssertFalse(refused.events.contains { $0.event == "encoderRelease" && $0.session == original })
            let alert = app.alerts["Audio Track Unavailable"]
            XCTAssertTrue(alert.waitForExistence(timeout: 8))
            alert.buttons["OK"].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
            try await checkActiveCue(at: "refused original Stop")
            active = original
        } else {
            _ = try await receipt("release", method: "POST")
            let changed = try await wait("The new exact rendition must start after the original Stop and release.") {
                $0.events.contains { $0.event == "start" && $0.session != original && $0.source == source && $0.authorized }
            }
            let replacement = try XCTUnwrap(changed.events.first { $0.event == "start" && $0.session != original })
            active = try XCTUnwrap(replacement.session)
            XCTAssertTrue(exact(replacement, in: active))
            XCTAssertEqual(replacement.status, 204)
            XCTAssertEqual(replacement.method, "Transcode")
            XCTAssertEqual(replacement.paused, true)
            XCTAssertEqual(Double(try XCTUnwrap(replacement.ticks)), Double(pausedTicks), accuracy: 2_500_000)
            let stop = try XCTUnwrap(changed.events.firstIndex { $0.event == "stop" && $0.status == 204 && exact($0, in: original) })
            let release = try XCTUnwrap(changed.events.firstIndex {
                $0.event == "encoderRelease" && $0.session == original && $0.status == 204 && $0.authorized
            })
            let start = try XCTUnwrap(changed.events.firstIndex { $0.event == "start" && exact($0, in: active) })
            XCTAssertLessThan(stop, release)
            XCTAssertLessThan(release, start)
            let delivered = try await wait("Decode the Japanese signal from the replacement stock media rendition.") {
                signal(880, in: $0, session: active)
            }
            XCTAssertFalse(signal(440, in: delivered, session: active))
            let replacementPlaylists = delivered.playlists.filter { $0.session == active && $0.source == source }
            XCTAssertFalse(replacementPlaylists.isEmpty)
            XCTAssertTrue(replacementPlaylists.allSatisfy { $0.subtitleIndex == "-1" && $0.audioGroups <= 1 })
            try await checkActiveCue(at: "Japanese replacement pause")
        }

        reveal(audio, message: "The native Audio menu remains available on the retained stream.")
        XCTAssertTrue((audio.value as? String)?.contains(expectsReplacement ? "Japanese" : "English") == true)
        if let bitmap {
            reveal(captions, message: "The original embedded bitmap must remain selected on the retained rendition.")
            XCTAssertTrue((captions.value as? String)?.contains(bitmap.name) == true)
        } else if captionIndex == nil {
            if expectsReplacement { attach(app.screenshot(), named: "Native stock iPhone HLS Japanese after switching") }
            reveal(captions, message: "Confirm native Subtitles Off on the retained original source.")
            XCTAssertEqual(captions.value as? String, "Off")
        }

        func canonicalID(_ id: String) -> String {
            (UUID(uuidString: id)?.uuidString.replacingOccurrences(of: "-", with: "") ?? id).lowercased()
        }
        if let episode, let next = episode.next {
            let carriesBitmap = activePGS
            let nextBitmap = carriesBitmap && mode != "ambiguous-bitmap" ? try XCTUnwrap(next.bitmapIndex) : nil
            if let nextBitmap {
                XCTAssertNotEqual(nextBitmap, bitmap?.index, "The successor carries a separately indexed bitmap.")
            }
            func nextPlaybackEvent(_ event: SubtitleReport) -> Bool {
                ["negotiate", "edl", "hls", "start", "progress", "stop", "subtitle"].contains(event.event)
                    && (canonicalID(event.item) == canonicalID(next.item) || event.source.map(canonicalID) == canonicalID(next.source))
            }
            XCTAssertEqual(next.item, episode.sibling)
            let originalClock: Int64
            if manualPick {
                let beforeBrowsing = try await receipt()
                originalClock = try XCTUnwrap(beforeBrowsing.events.last {
                    exact($0, in: active) && ($0.event == "progress" || $0.event == "start") && $0.paused == true
                }?.ticks)
                XCTAssertLessThan(originalClock, next.originalEnd)
                let picker = app.buttons["playback.episodes.open"].firstMatch
                let currentRow = app.buttons["playback.episodes.item." + item].firstMatch
                let successorRow = app.buttons["playback.episodes.item." + next.item].firstMatch
                func openEpisodes() {
                    reveal(picker, message: "Native Episodes must remain reachable on the paused Japanese rendition.")
                    tap(picker.frame, in: app)
                    XCTAssertTrue(currentRow.waitForExistence(timeout: 10), app.debugDescription)
                    XCTAssertTrue(successorRow.waitForExistence(timeout: 8) && successorRow.isHittable, app.debugDescription)
                }
                openEpisodes()
                let done = app.navigationBars["Episodes"].buttons["Done"].firstMatch
                XCTAssertTrue(done.waitForExistence(timeout: 6) && done.isHittable)
                done.tap()
                XCTAssertTrue(currentRow.waitForNonExistence(timeout: 8))
                let cancelled = try await receipt()
                XCTAssertFalse(cancelled.events.dropFirst(beforeBrowsing.events.count).contains {
                    $0.event == "stop" || $0.event == "stopPending" || $0.event == "encoderRelease" || $0.item == next.item
                })
                XCTAssertEqual(cancelled.events.last {
                    exact($0, in: active) && ($0.event == "progress" || $0.event == "start")
                }?.ticks, originalClock)
                reveal(audio, message: "Cancel must return to the original Japanese audio control.")
                XCTAssertTrue((audio.value as? String)?.contains("Japanese") == true)
                if carriesBitmap || carriesSRT {
                    XCTAssertTrue(app.buttons["Play/Pause"].firstMatch.exists)
                    try await checkActiveCue(at: "after dismissing Episodes")
                } else {
                    XCTAssertTrue(resume.exists)
                }
                openEpisodes()
                attach(app.screenshot(), named: "Exact iPhone HLS manual Episodes picker")
                successorRow.tap()
            } else {
                originalClock = next.originalEnd
                toggleTransport(from: resume, to: pause)
                let playNext = app.buttons["playback.next-up.play"].firstMatch
                if let creditsStart = episode.creditsStart, let creditsEnd = episode.creditsEnd {
                    _ = try await wait("Stock must provide an authenticated Outro for the exact original Episode.") {
                        $0.events.contains { $0.event == "segments" && $0.item == item && $0.authorized && $0.status == 200 }
                    }
                    XCTAssertTrue(playNext.waitForExistence(timeout: 23), app.debugDescription)
                    XCTAssertFalse(app.buttons["Skip Credits"].firstMatch.exists)
                    let beforePause = try await receipt().events.count
                    toggleTransport(from: pause, to: resume)
                    let credits = try await wait("Native Pause must hold the exact Japanese source inside its playable Credits.") {
                        $0.events.dropFirst(beforePause).contains { $0.event == "progress" && exact($0, in: active)
                            && $0.paused == true && (creditsStart..<creditsEnd).contains($0.ticks ?? -1) }
                    }
                    let clock = try XCTUnwrap(credits.events.last {
                        $0.event == "progress" && exact($0, in: active) && $0.paused == true
                    }?.ticks)
                    XCTAssertLessThan(clock, originalClock)
                    XCTAssertFalse(credits.events.contains { $0.event.hasPrefix("stop") && $0.session == active })
                    XCTAssertFalse(credits.events.contains { $0.item == next.item || $0.source == next.source })
                    if let caption {
                        try checkCue(caption, at: "original Japanese episode paused during Credits")
                    } else {
                        try await assertExternalPGSPixels(.green, in: app, stage: "original Japanese episode paused during Credits")
                    }
                    print("The original Episode paused in its authenticated Outro at source ticks \(clock).")
                } else {
                    _ = try await wait("The Japanese original Episode must naturally finish at its exact source end.",
                                       timeout: .seconds(42)) {
                        $0.events.contains { $0.event == "stopPending" && exact($0, in: active) }
                    }
                    XCTAssertTrue(playNext.waitForExistence(timeout: 10), app.debugDescription)
                }
                XCTAssertTrue(playNext.isHittable, app.debugDescription)
                XCTAssertTrue(playNext.label.contains(next.title) || app.staticTexts[next.title].firstMatch.exists)
                let countdown = app.descendants(matching: .any)["playback.next-up.countdown"].firstMatch
                if autoplay {
                    XCTAssertTrue(countdown.waitForExistence(timeout: 4), app.debugDescription)
                    let remaining = try XCTUnwrap(countdown.label.split(separator: ":").last.flatMap { Int($0) })
                    XCTAssertTrue((1...timeoutSeconds).contains(remaining), countdown.label)
                    try await Task.sleep(for: .seconds(remaining) + .milliseconds(800))
                } else {
                    XCTAssertFalse(countdown.exists)
                    playNext.tap()
                }
            }
            let held = try await wait("The exact selected Japanese session must send Stop before the successor can open.") {
                $0.events.contains { $0.event == "stopPending" && exact($0, in: active) }
            }
            XCTAssertEqual(held.events.last { $0.event == "stopPending" && exact($0, in: active) }?.ticks, originalClock)
            let confirmations = held.events.filter { $0.item == next.item || $0.source == next.source }
            XCTAssertEqual(confirmations.count, manualPick ? 1 : 0)
            XCTAssertTrue(confirmations.allSatisfy { $0.event == "metadata" && $0.authorized && $0.status == 200 })
            XCTAssertFalse(held.events.contains(where: nextPlaybackEvent), "The successor must remain idle while the exact old Stop is held.")
            XCTAssertFalse(held.events.contains { $0.event == "encoderRelease" && $0.session == active })
            if mode == "close-held" {
                await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true, scrollsToReturnedTitle: true)
                let beforeRelease = try await receipt()
                XCTAssertFalse(beforeRelease.events.contains { $0.event == "stop" && exact($0, in: active) })
                _ = try await receipt("release-next", method: "POST")
                let closed = try await wait("The retired player must still release its exact accepted Stop and encoder once.") {
                    $0.events.contains { $0.event == "stop" && $0.status == 204 && exact($0, in: active) }
                        && $0.events.contains { $0.event == "encoderRelease" && $0.session == active && $0.status == 204 && $0.authorized }
                }
                XCTAssertEqual(closed.events.filter { $0.item == next.item || $0.source == next.source }.map(\.event), ["metadata"])
                for event in ["start", "stop", "encoderRelease"] {
                    XCTAssertEqual(closed.events.filter { $0.event == event }.compactMap(\.session), [original, active])
                }
                XCTAssertEqual(closed.viewerConfigurationWrites, 0)
                return
            }
            _ = try await receipt("release-next", method: "POST")
            if earlyCredits || carriesSRT {
                let pendingEncoder = try await wait("The exact accepted old Stop must be followed by the held encoder release.") {
                    $0.events.contains { $0.event == "encoderPending" && exact($0, in: active) }
                }
                XCTAssertTrue(pendingEncoder.events.contains {
                    $0.event == "stop" && exact($0, in: active) && $0.status == 204 && $0.ticks == originalClock
                })
                XCTAssertFalse(pendingEncoder.events.contains { $0.event == "encoderRelease" && $0.session == active })
                XCTAssertFalse(pendingEncoder.events.contains(where: nextPlaybackEvent))
                if !manualPick {
                    XCTAssertFalse(pendingEncoder.events.contains { $0.item == next.item || $0.source == next.source })
                }
                _ = try await receipt("release-next-encoder", method: "POST")
            }

            if mode == "refused" || mode == "release-refused" {
                let deniedEvent = mode == "refused" ? "stop" : "encoderRelease"
                let denial = try await wait("The exact transitioning session cleanup must be refused by the controlled fixture.") {
                    $0.events.contains { $0.event == deniedEvent && $0.session == active && $0.status == 409 && $0.authorized }
                }
                XCTAssertFalse(denial.events.contains(where: nextPlaybackEvent))
                let alert = app.alerts["Playback Unavailable"].firstMatch
                XCTAssertTrue(alert.waitForExistence(timeout: 10), app.debugDescription)
                let retainsOriginal = manualPick && mode == "refused"
                alert.buttons[retainsOriginal ? "OK" : "Close Player"].tap()
                let closed: Receipt
                if retainsOriginal {
                    XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
                    if carriesBitmap { try await checkActiveCue(at: "refused manual Episode Stop") }
                    let retained = try await receipt()
                    XCTAssertTrue(signal(880, in: retained, session: active))
                    XCTAssertFalse(retained.events.contains { $0.event == "encoderRelease" && $0.session == active })
                    XCTAssertEqual(retained.events.last {
                        exact($0, in: active) && ($0.event == "progress" || $0.event == "start")
                    }?.ticks, originalClock)
                    toggleTransport(from: resume, to: pause)
                    let moving = try await wait("Native Play must retain the exact original source after refusal.") {
                        $0.events.dropFirst(retained.events.count).contains {
                            $0.event == "progress" && exact($0, in: active) && $0.paused == false && ($0.ticks ?? 0) > originalClock
                        }
                    }
                    toggleTransport(from: pause, to: resume)
                    _ = try await wait("The retained source must pause after advancing and before native Close.") {
                        $0.events.dropFirst(moving.events.count).contains {
                            $0.event == "progress" && exact($0, in: active) && $0.paused == true && ($0.ticks ?? 0) > originalClock
                        }
                    }
                    await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true, scrollsToReturnedTitle: true)
                    closed = try await wait("Close accepts one final Stop and releases the retained original encoder.") {
                        $0.events.contains { $0.event == "stop" && $0.status == 204 && exact($0, in: active) }
                            && $0.events.contains { $0.event == "encoderRelease" && $0.session == active && $0.status == 204 && $0.authorized }
                    }
                } else {
                    XCTAssertTrue(app.buttons["detail.play"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
                    closed = try await receipt()
                }
                XCTAssertEqual(closed.events.filter { $0.event == "start" }.compactMap(\.session), [original, active])
                XCTAssertFalse(closed.events.contains(where: nextPlaybackEvent))
                XCTAssertEqual(closed.events.filter { $0.event == "stop" && $0.session == active }.map(\.status),
                               retainsOriginal ? [409, 204] : [mode == "refused" ? 409 : 204])
                if manualPick || carriesBitmap {
                    XCTAssertEqual(closed.events.filter { $0.item == next.item || $0.source == next.source }.map(\.event),
                                   manualPick ? ["metadata"] : [])
                    XCTAssertEqual(closed.events.filter { $0.event == "encoderRelease" && $0.session == active }.map(\.status),
                                   [mode == "release-refused" ? 409 : 204])
                }
                if let bitmap {
                    XCTAssertEqual(closed.events.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex), [bitmap.index])
                }
                XCTAssertEqual(closed.viewerConfigurationWrites, 0)
                return
            }

            let changed = try await wait("The exact authorized successor must begin on its own HLS source.") {
                $0.events.contains { $0.event == "start" && $0.item == next.item && $0.source == next.source && $0.authorized }
            }
            let opened = try XCTUnwrap(changed.events.first { $0.event == "start" && $0.item == next.item })
            let nextSession = try XCTUnwrap(opened.session)
            XCTAssertNotEqual(nextSession, active)
            XCTAssertEqual(opened.method, "Transcode")
            XCTAssertEqual(opened.ticks, next.startTicks)
            let delivered = try await wait("Decode one actual single-rendition successor audio signal.") {
                $0.signals.contains { $0.authorized && $0.session == nextSession && $0.source == next.source }
            }
            let frequency = try XCTUnwrap(delivered.signals.first { $0.session == nextSession && $0.source == next.source }?.frequency)
            let ambiguous = mode == "ambiguous"
            if carriesSRT {
                if mode == "missing-srt" {
                    XCTAssertNil(next.sidecar)
                    XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
                } else {
                    let stage = manualPick ? "manual successor original EDL start" : "Next Up successor original EDL start"
                    try checkCue(XCTUnwrap(next.sidecar), at: stage)
                }
            }
            if nextBitmap != nil {
                try await assertExternalPGSPixels(.green, in: app, stage: "picked successor at its original EDL start")
            } else if carriesBitmap {
                try await assertExternalPGSPixels(nil, in: app, stage: "ambiguous successor kept captions Off")
            }
            XCTAssertEqual(Double(frequency), ambiguous ? 520 : 960, accuracy: 35,
                           "The exact iPhone Episode transition must carry the mapped HLS audio, or retain default English for ambiguous metadata.")
            let stopped = try XCTUnwrap(delivered.events.firstIndex {
                $0.event == "stop" && $0.status == 204 && exact($0, in: active)
            })
            let released = try XCTUnwrap(delivered.events.firstIndex {
                $0.event == "encoderRelease" && $0.session == active && $0.status == 204 && $0.authorized
            })
            let firstSuccessorMedia = try XCTUnwrap(delivered.events.firstIndex(where: nextPlaybackEvent))
            XCTAssertLessThan(stopped, released)
            XCTAssertLessThan(released, firstSuccessorMedia)
            let playlists = delivered.playlists.filter { $0.session == nextSession && $0.source == next.source }
            XCTAssertFalse(playlists.isEmpty)
            XCTAssertTrue(playlists.allSatisfy { $0.subtitleIndex == "-1" && $0.audioGroups <= 1 })
            let verifiedMetadata = try XCTUnwrap(delivered.events.firstIndex {
                $0.event == "metadata" && $0.item == next.item && $0.authorized && $0.status == 200
            })
            if manualPick { XCTAssertLessThan(verifiedMetadata, stopped) }
            else { XCTAssertLessThan(released, verifiedMetadata) }
            XCTAssertTrue(delivered.events.contains {
                $0.event == "negotiate" && $0.item == next.item && $0.source == next.source && $0.authorized
                    && $0.requestedAudioIndex == next.audioIndex && $0.requestedSubtitleIndex == -1 && $0.status == 200
            })
            func nextProgress(_ event: SubtitleReport) -> Bool {
                event.event == "progress" && event.item == next.item && event.source == next.source
                    && event.session == nextSession && event.authorized
            }
            let movingNext = try await wait("The successor must play past its original EDL start before testing native controls.") {
                $0.events.contains { nextProgress($0) && $0.paused == false && ($0.ticks ?? 0) > next.startTicks }
            }
            toggleTransport(from: pause, to: resume)
            let pausedNext = try await wait("Native Pause must hold the exact Next Up successor.") {
                $0.events.dropFirst(movingNext.events.count).contains { nextProgress($0) && $0.paused == true }
            }
            let pausedAt = try XCTUnwrap(pausedNext.events.last { nextProgress($0) && $0.paused == true }?.ticks)
            reveal(audio, message: "The successor must offer the native exact-source audio action.")
            XCTAssertTrue((audio.value as? String)?.contains(ambiguous ? "English" : "Japanese") == true)
            if let sidecar = next.sidecar {
                try checkCue(sidecar, at: manualPick ? "paused manual successor" : "paused Next Up successor")
            } else {
                XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
            }
            if (carriesBitmap && nextBitmap == nil) || (carriesSRT && next.sidecar == nil) {
                reveal(captions, message: "The successor must retain explicit Off without a matching primary caption.")
                XCTAssertEqual(captions.value as? String, "Off")
            }
            attach(app.screenshot(), named: manualPick ? "Exact iPhone manual HLS successor" : "Exact iPhone Next Up HLS successor")
            toggleTransport(from: resume, to: pause)
            let resumed = try await wait("Native Play resumes the same successor and its exact source clock.") {
                $0.events.dropFirst(pausedNext.events.count).contains { nextProgress($0) && $0.paused == false && ($0.ticks ?? 0) > pausedAt }
            }
            if manualPick || carriesBitmap {
                toggleTransport(from: pause, to: resume)
                _ = try await wait("The moving successor must pause on the same advanced source before native Close.") {
                    $0.events.dropFirst(resumed.events.count).contains { nextProgress($0) && $0.paused == true && ($0.ticks ?? 0) > pausedAt }
                }
            }
            await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true, scrollsToReturnedTitle: true)
            let final = try await wait("Close must retire the exact successor and only its own encoder.") {
                $0.events.contains { $0.event == "stop" && $0.item == next.item && $0.source == next.source
                    && $0.session == nextSession && $0.status == 204 && $0.authorized && ($0.ticks ?? 0) > pausedAt }
                && $0.events.contains { $0.event == "encoderRelease" && $0.session == nextSession && $0.status == 204 && $0.authorized }
            }
            XCTAssertEqual(final.events.filter { $0.event == "start" }.compactMap(\.session), [original, active, nextSession])
            XCTAssertEqual(final.events.filter { $0.event == "stop" && $0.status == 204 }.compactMap(\.session),
                           [original, active, nextSession])
            XCTAssertEqual(final.events.filter { $0.event == "encoderRelease" && $0.status == 204 }.compactMap(\.session),
                           [original, active, nextSession])
            XCTAssertTrue(final.events.filter { ["start", "stop", "progress", "hls"].contains($0.event) }.allSatisfy {
                let role = $0.session == nextSession ? (next.item, next.source) : (item, source)
                return $0.authorized && canonicalID($0.item) == canonicalID(role.0)
                    && $0.source.map(canonicalID) == canonicalID(role.1)
            })
            XCTAssertFalse(final.events.contains { $0.source.map(canonicalID) == canonicalID(episode.decoy) })
            let subtitleReads = final.events.filter { $0.event == "subtitle" }
            if let originalIndex = bitmap?.index ?? caption?.index {
                let successorIndex = nextBitmap ?? next.sidecar?.index
                let expected = [(item, source, originalIndex)] + (successorIndex.map { [(next.item, next.source, $0)] } ?? [])
                XCTAssertEqual(subtitleReads.compactMap(\.subtitleIndex), expected.map { $0.2 })
                XCTAssertEqual(subtitleReads.map { canonicalID($0.item) }, expected.map { canonicalID($0.0) })
                XCTAssertEqual(subtitleReads.compactMap { $0.source.map(canonicalID) }, expected.map { canonicalID($0.1) })
                XCTAssertTrue(subtitleReads.allSatisfy { $0.authorized && $0.status == 200 })
            } else {
                XCTAssertTrue(subtitleReads.isEmpty)
            }
            XCTAssertEqual(final.viewerConfigurationWrites, 0)
            return
        }

        let beforeResume = try await receipt().events.count
        toggleTransport(from: resume, to: pause)
        _ = try await wait("Native Play moves the retained original source clock.") {
            $0.events.dropFirst(beforeResume).contains {
                $0.event == "progress" && $0.paused == false && ($0.ticks ?? 0) > pausedTicks && exact($0, in: active)
                    && (!activePGS || ($0.ticks ?? 0) >= 160_000_000)
            }
        }
        if activePGS { try await assertExternalPGSPixels(.green, in: app, stage: "after the later EDL cut") }
        toggleTransport(from: pause, to: resume)
        let heldAgain = try await wait("The exact continued stream pauses before Close.") {
            $0.events.dropFirst(beforeResume).contains { $0.event == "progress" && $0.paused == true && exact($0, in: active) }
        }
        let beforeClose = heldAgain.events.count
        await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true, scrollsToReturnedTitle: true)
        let closed = try await wait("One accepted Stop and encoder release retire the exact retained HLS session.") {
            let final = $0.events.dropFirst(beforeClose)
            return final.contains { $0.event == "stop" && $0.status == 204 && exact($0, in: active) }
                && final.contains { $0.event == "encoderRelease" && $0.session == active && $0.authorized && $0.status == 204 }
        }
        XCTAssertEqual(closed.events.filter { $0.event == "start" }.compactMap(\.session),
                       expectsReplacement ? [original, active] : [original])
        XCTAssertEqual(closed.events.filter { $0.event == "stop" && $0.status == 204 }.compactMap(\.session),
                       expectsReplacement ? [original, active] : [original])
        if activePGS || episodeCaption {
            XCTAssertEqual(closed.events.dropFirst(beforeClose).filter {
                $0.event == "encoderRelease" && $0.session == active && $0.authorized
            }.map(\.status), [204])
            XCTAssertTrue(closed.events.filter { $0.event == "negotiate" }.allSatisfy { $0.requestedSubtitleIndex == -1 })
        }
        XCTAssertTrue(closed.events.filter { ["start", "progress", "stop", "hls"].contains($0.event) }.allSatisfy {
            canonicalID($0.item) == canonicalID(item) && $0.source.map(canonicalID) == canonicalID(source) && $0.authorized
        })
        if let episode {
            let excludedItems = Set([episode.series, episode.season, episode.sibling].map(canonicalID))
            XCTAssertFalse(closed.events.contains {
                ["negotiate", "edl", "hls", "start", "stop"].contains($0.event) &&
                    (excludedItems.contains(canonicalID($0.item)) || $0.source.map(canonicalID) == canonicalID(episode.decoy))
            })
        }
        if let captionIndex {
            let reads = closed.events.filter { $0.event == "subtitle" }
            XCTAssertEqual(reads.count, 1, "The accepted or refused handoff keeps the one authorized cue without re-reading it.")
            XCTAssertTrue(reads.allSatisfy {
                $0.authorized && $0.status == 200 && canonicalID($0.item) == canonicalID(item)
                    && $0.source.map(canonicalID) == canonicalID(source) && $0.subtitleIndex == captionIndex
            })
        }
        XCTAssertEqual(closed.viewerConfigurationWrites, 0)
    }

    @MainActor
    func testStockJellyfinIPhonePlayerButtonsControlOnlyOptionalQuality() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_IPHONE_PLAYER_QUALITY"] == "1",
              let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let username = env["MOONFIN_BROWSE_SEARCH_USER"],
              let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"], let viewer = env["MOONFIN_TV_CAPTION_PRIMARY_ID"],
              let peer = env["MOONFIN_TV_CAPTION_PEER_NAME"], let peerPassword = env["MOONFIN_TV_CAPTION_PEER_PASSWORD"],
              let peerID = env["MOONFIN_TV_CAPTION_PEER_ID"], let item = env["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = env["MOONFIN_TV_PLAYBACK_INFO_SOURCE"], let edition = env["MOONFIN_TV_PLAYBACK_INFO_CUT"],
              !edition.isEmpty else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Quality visibility fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO", "-applyEDL", "YES",
                               "-maximumBitrate", "8000000", "-playback.skipForwardSeconds", "10"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)

        func tapVisible(_ control: XCUIElement) {
            XCTAssertTrue(control.waitForExistence(timeout: 8) && control.isHittable, app.debugDescription)
            control.tap()
        }
        func reopen(as name: String) {
            app.terminate()
            app.launch()
            tapVisible(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch)
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
        }
        let panel = app.navigationBars["Player Buttons"]
        let toggle = app.switches["settings.playback.playerButtons.quality"].firstMatch
        func checkSetting(isShown: Bool, changeTo desired: Bool? = nil, search query: String = "Player Buttons") {
            openStockTab("Settings", in: app)
            let search = app.searchFields.firstMatch
            tapVisible(search)
            if search.value as? String != query { search.typeText(query) }
            tapVisible(app.buttons["settings.search.result.player-buttons"].firstMatch)
            XCTAssertTrue(panel.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(toggle.waitForExistence(timeout: 5),
                          "The native iPhone Player Buttons screen must offer Quality. \(app.debugDescription)")
            XCTAssertEqual(toggle.value as? String, isShown ? "1" : "0")
            XCTAssertEqual(app.switches["settings.playback.playerButtons.info"].firstMatch.value as? String, "1")
            XCTAssertEqual(app.switches["settings.playback.playerButtons.speed"].firstMatch.value as? String, "1")
            if let desired {
                XCTAssertTrue(toggle.isHittable, app.debugDescription)
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
                let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", desired ? "1" : "0"),
                                                      object: toggle)
                XCTAssertEqual(XCTWaiter.wait(for: [value], timeout: 5), .completed, app.debugDescription)
            }
            tapVisible(panel.buttons.firstMatch)
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8), app.debugDescription)
        }
        checkSetting(isShown: true, changeTo: false)
        reopen(as: username)
        checkSetting(isShown: false)

        enum Occurrence { case hidden, peer, restored }
        let title = "Playback Diagnostics Fixture"
        let quality = app.buttons["playback.streamingQuality"].firstMatch
        let speed = app.buttons["playback.speed"].firstMatch
        let info = app.buttons["playback.information.open"].firstMatch
        let pause = nativeTransport(in: app, paused: false).firstMatch
        let resume = nativeTransport(in: app, paused: true).firstMatch

        func play(_ occurrence: Occurrence, viewer expectedViewer: String) async throws {
            openStockResultFromSearch(title, item: item, in: app)
            let version = app.buttons["detail.version"].firstMatch
            for _ in 0..<5 where !version.isHittable { app.swipeUp() }
            tapVisible(version)
            tapVisible(app.buttons[edition].firstMatch)
            let selected = NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", edition, edition)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: version)], timeout: 6),
                           .completed)
            let playButton = app.buttons["detail.play"].firstMatch
            for _ in 0..<5 where !playButton.isHittable { app.swipeDown() }
            let initialCount = try await stockSubtitleReports(address: address, key: key).count
            func reports() async throws -> [SubtitleReport] {
                Array(try await stockSubtitleReports(address: address, key: key).dropFirst(initialCount))
            }
            func waitFor(_ description: String, after count: Int = 0,
                         matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
                let deadline = ContinuousClock.now + .seconds(23)
                repeat {
                    if let found = try await reports().dropFirst(count).first(where: predicate) { return found }
                    try await Task.sleep(for: .milliseconds(140))
                } while ContinuousClock.now < deadline
                return try XCTUnwrap(nil as SubtitleReport?, description)
            }
            func isExact(_ event: SubtitleReport) -> Bool {
                func normalized(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
                return event.authorized && event.captionViewer == expectedViewer && normalized(event.item) == normalized(item)
                    && (event.event == "encoderRelease" || event.source.map(normalized) == normalized(source))
            }

            tapVisible(playButton)
            let start = try await waitFor("Start the exact selected authorized edition.") { $0.event == "start" && isExact($0) }
            let initialSession = try XCTUnwrap(start.session)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.ticks, 40_000_000)
            func pausedProgress(_ event: SubtitleReport) -> Bool {
                event.event == "progress" && event.session == initialSession && isExact(event) && event.paused == true
            }
            let beforePause = try await reports().count
            PlaybackChromeUITests.tapNativeTransport(pause, until: resume, in: app)
            XCTAssertTrue(resume.isHittable, app.debugDescription)
            var held = try await waitFor("Native Pause holds the exact original Direct Play session.", after: beforePause,
                                         matching: pausedProgress)
            if !info.isHittable { tapPicture(in: app) }
            XCTAssertTrue(info.isHittable && speed.isHittable && app.playerCloseControl.isHittable, app.debugDescription)

            var activeSession = initialSession
            var expectedSessions = [initialSession]
            var expectedBitrates: [Int?] = [8_000_000]
            var expectedEncoderSessions: [String?] = []
            if occurrence == .hidden {
                XCTAssertFalse(quality.exists, "The optional Quality action stays hidden with native transport visible.")
                attach(XCUIScreen.main.screenshot(), named: "Hidden iPhone Quality with the native transport")
                let center = resume.frame
                let forward = app.buttons.allElementsBoundByIndex.filter { button in
                    button.isHittable && abs(button.frame.midY - center.midY) < 4 && button.frame.midX > center.maxX
                }
                XCTAssertEqual(forward.count, 1, app.debugDescription)
                let beforeSeekTicks = try XCTUnwrap(held.ticks)
                let beforeSeek = try await reports().count
                tapVisible(try XCTUnwrap(forward.first))
                let seek = try await waitFor("Native seek retains the authorized paused original.", after: beforeSeek) {
                    pausedProgress($0) && ($0.ticks ?? 0) > beforeSeekTicks + 80_000_000
                }
                XCTAssertEqual(Double(try XCTUnwrap(seek.ticks) - beforeSeekTicks) / 10_000_000, 10, accuracy: 0.4)
                let beforeResume = try await reports().count
                PlaybackChromeUITests.tapNativeTransport(resume, until: pause, in: app)
                _ = try await waitFor("Native Play moves the same original playback.", after: beforeResume) {
                    $0.event == "progress" && $0.session == initialSession && isExact($0) && $0.paused == false
                }
                let beforeRepause = try await reports().count
                PlaybackChromeUITests.tapNativeTransport(pause, until: resume, in: app)
                held = try await waitFor("Native Pause holds the resumed original.", after: beforeRepause, matching: pausedProgress)
            } else {
                XCTAssertTrue(quality.waitForExistence(timeout: 8) && quality.isHittable, app.debugDescription)
                XCTAssertEqual(quality.value as? String, "8 Mbps")
            }

            if occurrence == .restored {
                let heldTicks = try XCTUnwrap(held.ticks)
                func chooseQuality(_ label: String) {
                    if !quality.isHittable { tapPicture(in: app) }
                    tapVisible(quality)
                    let option = app.buttons[label].firstMatch
                    XCTAssertTrue(option.waitForExistence(timeout: 6), app.debugDescription)
                    let collection = app.collectionViews.containing(NSPredicate(format: "label == %@", label)).firstMatch
                    for _ in 0..<4 where !option.isHittable && collection.exists { collection.swipeUp(velocity: .slow) }
                    tapVisible(option)
                }
                chooseQuality("2 Mbps")
                let pending = try await waitFor("The old exact Stop is held by the stock fixture.") {
                    $0.event == "stopPending" && $0.session == initialSession && isExact($0)
                }
                XCTAssertEqual(pending.session, initialSession)
                let blocked = try await reports()
                XCTAssertEqual(blocked.filter { $0.event == "start" }.map(\.session), [initialSession])
                XCTAssertFalse(blocked.contains { $0.event == "stop" || $0.event == "encoderRelease" })
                _ = try await stockSubtitleReports(address: address, key: key, route: "release", method: "POST")
                let capped = try await waitFor("The actual 2 Mbps replacement starts after the original Stop.") {
                    $0.event == "start" && $0.session != initialSession && isExact($0)
                }
                let cappedSession = try XCTUnwrap(capped.session)
                XCTAssertEqual(capped.method, "Transcode")
                XCTAssertEqual(capped.paused, true)
                XCTAssertEqual(Double(try XCTUnwrap(capped.ticks) - heldTicks) / 10_000_000, 0, accuracy: 0.25)
                let switched = try await reports()
                let oldStop = try XCTUnwrap(switched.firstIndex { $0.event == "stop" && $0.session == initialSession && $0.status == 204 })
                let cappedStart = try XCTUnwrap(switched.firstIndex { $0.event == "start" && $0.session == cappedSession })
                XCTAssertLessThan(oldStop, cappedStart)
                XCTAssertTrue(switched.contains {
                    $0.event == "hls" && $0.session == cappedSession && $0.status == 200 && isExact($0)
                        && ($0.videoBitrate ?? Int.max) <= 2_000_000
                })
                if !quality.isHittable { tapPicture(in: app) }
                XCTAssertTrue(quality.isHittable && resume.isHittable, app.debugDescription)
                XCTAssertEqual(quality.value as? String, "2 Mbps")
                attach(XCUIScreen.main.screenshot(), named: "Restored iPhone Quality on the exact capped stream")
                let cappedTicks = try XCTUnwrap(capped.ticks)
                let beforeCappedPlay = try await reports().count
                PlaybackChromeUITests.tapNativeTransport(resume, until: pause, in: app)
                _ = try await waitFor("The elected stock HLS video advances under native Play.", after: beforeCappedPlay) {
                    $0.event == "progress" && $0.session == cappedSession && isExact($0) && $0.paused == false
                        && ($0.ticks ?? 0) > cappedTicks + 2_500_000
                }
                let beforeCappedPause = try await reports().count
                PlaybackChromeUITests.tapNativeTransport(pause, until: resume, in: app)
                let cappedPause = try await waitFor("Native Pause holds the actual capped source.", after: beforeCappedPause) {
                    $0.event == "progress" && $0.session == cappedSession && isExact($0) && $0.paused == true
                }
                let cappedHeldTicks = try XCTUnwrap(cappedPause.ticks)

                chooseQuality("Automatic")
                held = try await waitFor("Native Automatic returns to the exact original edition.") {
                    $0.event == "start" && $0.session != initialSession && $0.session != cappedSession && isExact($0)
                }
                activeSession = try XCTUnwrap(held.session)
                expectedSessions += [cappedSession, activeSession]
                expectedBitrates += [2_000_000, nil]
                expectedEncoderSessions = [cappedSession]
                XCTAssertEqual(held.method, "DirectPlay")
                XCTAssertEqual(held.paused, true)
                XCTAssertEqual(Double(try XCTUnwrap(held.ticks) - cappedHeldTicks) / 10_000_000, 0, accuracy: 0.25)
                let restored = try await reports()
                let cappedStop = try XCTUnwrap(restored.firstIndex { $0.event == "stop" && $0.session == cappedSession && $0.status == 204 })
                let released = try XCTUnwrap(restored.firstIndex {
                    $0.event == "encoderRelease" && $0.session == cappedSession && $0.status == 204 && isExact($0)
                })
                let directStart = try XCTUnwrap(restored.firstIndex { $0.event == "start" && $0.session == activeSession })
                XCTAssertLessThan(cappedStop, released)
                XCTAssertLessThan(released, directStart)
                if !quality.isHittable { tapPicture(in: app) }
                XCTAssertEqual(quality.value as? String, "Automatic")
            }

            await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true, scrollsToReturnedTitle: true)
            let stop = try await waitFor("Native Close finishes the exact active play session.") {
                $0.event == "stop" && $0.session == activeSession && $0.status == 204 && isExact($0)
            }
            XCTAssertEqual(stop.ticks, held.ticks)
            let events = try await reports()
            XCTAssertEqual(events.filter { $0.event == "negotiate" }.map(\.bitrate), expectedBitrates)
            XCTAssertEqual(events.filter { $0.event == "start" }.map(\.session), expectedSessions)
            let stops = events.filter { $0.event == "stop" }
            XCTAssertEqual(stops.map(\.session), expectedSessions)
            XCTAssertTrue(stops.allSatisfy { $0.status == 204 })
            XCTAssertEqual(events.filter { $0.event == "edl" && $0.status == 200 }.count, 1)
            XCTAssertTrue(events.allSatisfy(isExact))
            XCTAssertTrue(events.contains { $0.event == "stream" && $0.session == initialSession && $0.status == 206 })
            let releases = events.filter { $0.event == "encoderRelease" }
            XCTAssertEqual(releases.map(\.session), expectedEncoderSessions)
            XCTAssertTrue(releases.allSatisfy { $0.status == 204 })
            if occurrence != .restored { XCTAssertFalse(events.contains { $0.event == "hls" }) }
        }

        try await play(.hidden, viewer: viewer)
        openStockTab("Settings", in: app)
        let changeAccount = app.buttons["Switch or Add Account"].firstMatch
        for _ in 0..<5 where !changeAccount.isHittable { app.swipeDown() }
        tapVisible(changeAccount)
        signInToStockJellyfin(in: app, address: address, username: peer, password: peerPassword)
        checkSetting(isShown: true, search: "Quality")
        try await play(.peer, viewer: peerID)

        reopen(as: username)
        checkSetting(isShown: false, changeTo: true)
        try await play(.restored, viewer: viewer)
    }

    @MainActor
    func testStockJellyfinIPhoneLocksAndUnlocksLandscapeOnTheSamePlayback() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["MOONFIN_IPHONE_LANDSCAPE_LOCK"], ["portrait", "landscape"].contains(origin),
              let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let user = env["MOONFIN_BROWSE_SEARCH_USER"],
              let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"], let item = env["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = env["MOONFIN_TV_PLAYBACK_INFO_SOURCE"], let edition = env["MOONFIN_TV_PLAYBACK_INFO_CUT"],
              !edition.isEmpty else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Landscape Lock fixture.")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        device.orientation = .portrait
        defer { device.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO", "-applyEDL", "YES",
                               "-maximumBitrate", "0", "-playback.skipForwardSeconds", "10"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: user, password: password)

        let title = "Playback Diagnostics Fixture"
        let originIsLandscape = origin == "landscape"
        let window = app.windows.firstMatch
        let lock = app.buttons["playback.orientation.lock"].firstMatch
        let pause = nativeTransport(in: app, paused: false).firstMatch
        let resume = nativeTransport(in: app, paused: true).firstMatch
        let info = app.buttons["playback.information.open"].firstMatch
        let nativeClose = app.buttons["Close Button"].firstMatch

        func tapVisible(_ control: XCUIElement) {
            XCTAssertTrue(control.waitForExistence(timeout: 8) && control.isHittable, app.debugDescription)
            control.tap()
        }
        func waitForOrientation(landscape: Bool, description: String) async {
            let orientation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let viewport = window.frame
                guard !viewport.isEmpty else { return false }
                return landscape ? viewport.width > viewport.height : viewport.height > viewport.width
            }, object: nil)
            let observed = await XCTWaiter.fulfillment(of: [orientation], timeout: 10)
            XCTAssertEqual(observed, .completed, "\(description). Rendered frame: \(window.frame).")
        }
        func reports(route: String = "state") async throws -> [SubtitleReport] {
            try await stockSubtitleReports(address: address, key: key, route: route)
        }
        func waitFor(_ description: String, after count: Int = 0,
                     matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
            let deadline = ContinuousClock.now + .seconds(20)
            repeat {
                if let match = try await reports().dropFirst(count).first(where: predicate) { return match }
                try await Task.sleep(for: .milliseconds(140))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as SubtitleReport?, description)
        }
        func isExact(_ event: SubtitleReport) -> Bool {
            func normalized(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
            return event.authorized && normalized(event.item) == normalized(item)
                && event.source.map(normalized) == normalized(source)
        }

        openStockResultFromSearch(title, item: item, in: app)
        let version = app.buttons["detail.version"].firstMatch
        for _ in 0..<5 where !version.isHittable { app.swipeUp() }
        tapVisible(version)
        tapVisible(app.buttons[edition].firstMatch)
        let selected = NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", edition, edition)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: version)], timeout: 6),
                       .completed)
        if originIsLandscape { device.orientation = .landscapeLeft }
        await waitForOrientation(landscape: originIsLandscape, description: "Details should begin in the requested orientation")
        let play = app.buttons["detail.play"].firstMatch
        if originIsLandscape {
            let detailsScroll = app.scrollViews.firstMatch
            XCTAssertTrue(detailsScroll.exists, app.debugDescription)
            let lower = detailsScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.78))
            let upper = detailsScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.25))
            for _ in 0..<5 where !play.isHittable {
                if play.frame.midY > window.frame.midY {
                    lower.press(forDuration: 0.05, thenDragTo: upper)
                } else {
                    upper.press(forDuration: 0.05, thenDragTo: lower)
                }
            }
            if !play.isHittable {
                attach(XCUIScreen.main.screenshot(), named: "Landscape Details before the native Play interaction")
            }
        } else {
            for _ in 0..<5 where !play.isHittable { app.swipeDown() }
        }
        tapVisible(play)
        let start = try await waitFor("Play the exact selected authorized edition.") { $0.event == "start" && isExact($0) }
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.ticks, 40_000_000)
        await waitForOrientation(landscape: originIsLandscape, description: "Playback should keep the Details orientation")
        func currentProgress(_ event: SubtitleReport) -> Bool {
            event.event == "progress" && event.session == session && isExact(event)
        }
        let beforePause = try await reports().count
        PlaybackChromeUITests.tapNativeTransport(pause, until: resume, in: app)
        let paused = try await waitFor("Native Pause holds the exact original source.", after: beforePause) {
            currentProgress($0) && $0.paused == true
        }

        if !info.isHittable { tapPicture(in: app) }
        XCTAssertTrue(info.isHittable && nativeClose.isHittable, app.debugDescription)
        XCTAssertTrue(lock.waitForExistence(timeout: 5), "The native iPhone Jellyfin player must offer Landscape Lock.")
        XCTAssertEqual(lock.label, "Lock Landscape")
        tapVisible(lock)
        await waitForOrientation(landscape: true, description: "The lock action should display the player in landscape")
        XCTAssertEqual(lock.label, "Allow Rotation")
        let requestedLandscape = XCUIScreen.main.screenshot()
        attach(requestedLandscape, named: "Full display after the explicit landscape request")
        _ = try playbackOrientationFramebuffer(requestedLandscape.image, landscape: true)

        // A portrait hardware request must reach the real, still-landscape viewport.
        device.orientation = .landscapeRight
        await waitForOrientation(landscape: true, description: "The landscape player should remain wide after turning the phone")
        device.orientation = .portrait
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertGreaterThan(window.frame.width, window.frame.height, "A portrait offer must leave the locked scene in landscape.")
        }
        XCTAssertEqual(device.orientation, .portrait)
        if !resume.isHittable { tapPicture(in: app) }
        XCTAssertTrue(resume.isHittable && nativeClose.isHittable && lock.isHittable, app.debugDescription)
        let landscapeFrame = window.frame
        let shot = XCUIScreen.main.screenshot()
        attach(shot, named: "Physical portrait framebuffer with the locked landscape scene")
        let normalized = try playbackOrientationFramebuffer(shot.image, landscape: true)
        let pixels = try XCTUnwrap(normalized.cgImage)
        XCTAssertGreaterThan(pixels.width, pixels.height)
        for control in [nativeClose, resume, lock] {
            XCTAssertTrue(landscapeFrame.contains(control.frame), control.debugDescription)
            XCTAssertTrue(app.showsPlaybackControl(in: control.frame, screenshot: pixels, appBounds: app.frame),
                          "The control must render in the landscape framebuffer.")
        }
        XCTAssertFalse(resume.frame.intersects(lock.frame))
        let landscapeAttachment = XCTAttachment(image: normalized)
        landscapeAttachment.name = "Verified landscape picture and native controls with portrait device input"
        landscapeAttachment.lifetime = .keepAlways
        add(landscapeAttachment)

        let transport = resume.frame
        let forward = app.buttons.allElementsBoundByIndex.filter {
            $0.isHittable && abs($0.frame.midY - transport.midY) < 4 && $0.frame.midX > transport.maxX
        }
        XCTAssertEqual(forward.count, 1, app.debugDescription)
        let oldTicks = try XCTUnwrap(paused.ticks)
        let beforeSeek = try await reports().count
        tapVisible(try XCTUnwrap(forward.first))
        let seek = try await waitFor("The native landscape seek changes the original paused source time.", after: beforeSeek) {
            currentProgress($0) && $0.paused == true && ($0.ticks ?? 0) > oldTicks + 80_000_000
        }
        XCTAssertEqual(Double(try XCTUnwrap(seek.ticks) - oldTicks) / 10_000_000, 10, accuracy: 0.4)
        let beforePlay = try await reports().count
        PlaybackChromeUITests.tapNativeTransport(resume, until: pause, in: app)
        _ = try await waitFor("Native Play moves the same exact source in landscape.", after: beforePlay) {
            currentProgress($0) && $0.paused == false
        }
        let beforeRepause = try await reports().count
        PlaybackChromeUITests.tapNativeTransport(pause, until: resume, in: app)
        let held = try await waitFor("Native Pause holds the exact source before unlock.", after: beforeRepause) {
            currentProgress($0) && $0.paused == true
        }

        if !lock.isHittable { tapPicture(in: app) }
        tapVisible(lock)
        XCTAssertEqual(lock.label, "Lock Landscape")
        device.orientation = .landscapeLeft
        await waitForOrientation(landscape: true, description: "The unlocked player should follow a landscape turn")
        device.orientation = .portrait
        await waitForOrientation(landscape: false, description: "The unlocked player should follow a portrait turn")
        if !resume.isHittable { tapPicture(in: app) }
        XCTAssertTrue(resume.isHittable && lock.isHittable, app.debugDescription)
        let unlocked = XCUIScreen.main.screenshot()
        attach(unlocked, named: "Unlocked stock Jellyfin playback follows the portrait request")
        let portraitPixels = try playbackOrientationFramebuffer(unlocked.image, landscape: false)
        XCTAssertGreaterThan(portraitPixels.size.height, portraitPixels.size.width)

        if originIsLandscape {
            device.orientation = .landscapeLeft
            await waitForOrientation(landscape: true, description: "Return the device to the originating landscape for Close")
        }
        if !lock.isHittable { tapPicture(in: app) }
        tapVisible(lock)
        await waitForOrientation(landscape: true, description: "Lock the player again before using Close")
        if !nativeClose.isHittable { tapPicture(in: app) }
        let closingShot = XCUIScreen.main.screenshot()
        let closingImage = try playbackOrientationFramebuffer(closingShot.image, landscape: true)
        let closingPixels = try XCTUnwrap(closingImage.cgImage)
        XCTAssertTrue(app.showsPlaybackControl(in: nativeClose.frame, screenshot: closingPixels, appBounds: app.frame))
        await closeNativePlayer(in: app, returningTo: title, scrollsToReturnedTitle: true)
        await waitForOrientation(landscape: originIsLandscape, description: "Native Close should restore the originating Details orientation")
        let stop = try await waitFor("The same original stock play session accepts Close.") {
            $0.event == "stop" && $0.session == session && $0.status == 204 && isExact($0)
        }
        XCTAssertEqual(stop.ticks, held.ticks)
        let events = try await reports()
        XCTAssertEqual(events.filter { $0.event == "negotiate" }.count, 1)
        XCTAssertEqual(events.filter { $0.event == "edl" && $0.status == 200 }.count, 1)
        XCTAssertEqual(events.filter { $0.event == "start" }.map(\.session), [session])
        XCTAssertEqual(events.filter { $0.event == "stop" }.map(\.session), [session])
        XCTAssertTrue(events.allSatisfy(isExact))
        XCTAssertTrue(events.contains { $0.event == "stream" && $0.session == session && $0.status == 206 })
        XCTAssertFalse(events.contains { $0.event == "hls" || $0.event == "encoderRelease" })
        if originIsLandscape {
            device.orientation = .portrait
            await waitForOrientation(landscape: false, description: "Close should release the landscape policy from Details")
        }
    }

    private func playbackOrientationFramebuffer(_ image: UIImage, landscape: Bool) throws -> UIImage {
        let pixels = try XCTUnwrap(image.cgImage)
        // The framebuffer can follow the simulated display orientation. The authored
        // red top and blue bottom bars identify the actual rendered video orientation.
        let matchesAspect = (image.size.width > image.size.height) == landscape
        let orientations: [UIImage.Orientation] = matchesAspect ? [image.imageOrientation, .down] : [.left, .right]
        for orientation in orientations {
            let rotated = UIImage(cgImage: pixels, scale: 1, orientation: orientation)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let output = UIGraphicsImageRenderer(size: rotated.size, format: format).image { _ in
                rotated.draw(in: CGRect(origin: .zero, size: rotated.size))
            }
            if try containsUprightPlaybackBars(output) { return output }
        }
        return try XCTUnwrap(nil as UIImage?, "Expected the exact stock source's upright red and blue picture bars.")
    }

    private func containsUprightPlaybackBars(_ image: UIImage) throws -> Bool {
        let pixels = try XCTUnwrap(image.cgImage)
        let viewport = CGSize(width: pixels.width, height: pixels.height)
        let fittedWidth = min(viewport.width, viewport.height * 4 / 3)
        let fittedHeight = fittedWidth * 3 / 4
        let video = CGRect(x: (viewport.width - fittedWidth) / 2, y: (viewport.height - fittedHeight) / 2,
                           width: fittedWidth, height: fittedHeight)
        let top = video.minY + video.height * 0.05
        let bottom = video.maxY - video.height * 0.05
        func sample(x: CGFloat, y: CGFloat) -> (red: Int, blue: Int)? {
            let region = CGRect(x: x - 3, y: y - 3, width: 6, height: 6).integral
            guard let crop = pixels.cropping(to: region) else { return nil }
            var bytes = [UInt8](repeating: 0, count: 4)
            return bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1,
                                              bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return (Int(buffer[0]), Int(buffer[2]))
            }
        }
        for fraction in [0.25, 0.50, 0.75] {
            let x = video.minX + video.width * fraction
            guard let upper = sample(x: x, y: top), let lower = sample(x: x, y: bottom) else { continue }
            if upper.red > upper.blue + 28, lower.blue > lower.red + 28 { return true }
        }
        return false
    }

    // Translates mobile Cast: browsing preserves intent, selection pauses, and Back returns to the same source.
    @MainActor
    func testStockJellyfinIPhoneCastPausesOnlyForTheExactPerson() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let mode = fixture["MOONFIN_IPHONE_PLAYER_CAST"], !mode.isEmpty,
              let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let item = fixture["MOONFIN_TV_PLAYBACK_INFO_ITEM"], let source = fixture["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let edition = fixture["MOONFIN_TV_PLAYBACK_INFO_CUT"], !edition.isEmpty else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Movie Cast fixture.")
        }
        continueAfterFailure = false

        struct Receipt: Decodable {
            struct Credit: Decodable {
                let id: String
                let role: String
                let name: String
                let personName: String
            }
            struct PersonRead: Decodable {
                let id: String
                let status: Int
                let authorized: Bool
                let stopAccepted: Bool
            }
            struct TitleRead: Decodable, Equatable {
                let status: Int
                let authorized: Bool
            }
            let events: [SubtitleReport]
            let cast: [Credit]
            let castEvents: [PersonRead]
            let castTitleReads: [TitleRead]
            let castAppearanceReads: [PersonRead]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func waitForReport(_ message: String, after count: Int = 0, file: StaticString = #filePath,
                           line: UInt = #line, matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
            let deadline = ContinuousClock.now + .seconds(18)
            var events = try await receipt().events
            while !events.dropFirst(count).contains(where: predicate), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                events = try await receipt().events
            }
            return try XCTUnwrap(events.dropFirst(count).first(where: predicate), message, file: file, line: line)
        }

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        let title = "Playback Diagnostics Fixture"
        openStockResultFromSearch(title, item: item, in: app)
        let version = app.buttons["detail.version"].firstMatch
        for _ in 0..<4 where !version.isHittable { app.swipeUp() }
        XCTAssertTrue(version.isHittable)
        version.tap()
        let cut = app.buttons[edition].firstMatch
        XCTAssertTrue(cut.waitForExistence(timeout: 8))
        cut.tap()
        let selectedCut = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", edition, edition),
            object: version)
        XCTAssertEqual(XCTWaiter.wait(for: [selectedCut], timeout: 6), .completed)
        for _ in 0..<6 where !app.buttons["detail.play"].firstMatch.isHittable { app.swipeDown() }
        openPlayback(in: app)

        let start = try await waitForReport("Stock selected edition did not start.") { $0.event == "start" }
        let playbackSession = try XCTUnwrap(start.session)
        func exact(_ report: SubtitleReport) -> Bool {
            report.item == item && report.source == source && report.session == playbackSession && report.authorized
        }
        XCTAssertTrue(exact(start))
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.ticks, 40_000_000)
        let initial = try await receipt()
        XCTAssertEqual(initial.cast.count, 2)
        XCTAssertEqual(Set(initial.cast.map(\.name)).count, 1)
        XCTAssertEqual(Set(initial.cast.map(\.id)).count, 2)
        XCTAssertTrue(initial.castTitleReads.contains { $0.authorized && $0.status == 200 })
        let selected = try XCTUnwrap(initial.cast.first { $0.role == "Lighthouse Keeper" })
        let cast = app.buttons["playback.castAndCrew.open"]
        let done = app.buttons["playback.castAndCrew.done"]
        let nativePause = nativeTransport(in: app, paused: false).firstMatch
        let nativePlay = nativeTransport(in: app, paused: true).firstMatch

        func verifyTransport(paused: Bool) {
            let transport = paused ? nativePlay : nativePause
            func showsTransportAndCast() -> Bool {
                guard let pixels = XCUIScreen.main.screenshot().image.cgImage else { return false }
                let bounds = app.frame
                let controls = [app.playerCloseControl, transport, cast]
                guard !bounds.isEmpty, controls.allSatisfy(\.exists) else { return false }
                return controls.allSatisfy { app.showsPlaybackControl(in: $0.frame, screenshot: pixels, appBounds: bounds) }
            }
            if !showsTransportAndCast() { tapPicture(in: app) }
            let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in showsTransportAndCast() }, object: nil)
            let result = XCTWaiter.wait(for: [shown], timeout: 5)
            if result != .completed {
                attach(XCUIScreen.main.screenshot(), named: "Visible controls after returning from Cast")
            }
            XCTAssertEqual(result, .completed, "One picture tap must reveal native transport and Cast together when they are hidden.")
            let closeControls = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["playback-close", "Close Button"]))
            XCTAssertEqual(closeControls.allElementsBoundByIndex.filter(\.isHittable).count, 1)
            XCTAssertEqual(nativeTransport(in: app, paused: paused).allElementsBoundByIndex.filter(\.isHittable).count, 1)
        }
        func openCast() {
            if !cast.exists || !cast.isHittable { tapPicture(in: app) }
            XCTAssertTrue(cast.waitForExistence(timeout: 4) && cast.isHittable,
                          "The regular iPhone Jellyfin Movie player must offer Cast & Crew.")
            let target = cast.frame
            XCTAssertTrue(app.showsPlaybackControl(in: target), "Cast & Crew must be visible in the native chrome.")
            XCTAssertGreaterThanOrEqual(target.width, 43.9)
            XCTAssertGreaterThanOrEqual(target.height, 43.9)
            tap(target, in: app)
            let opened = done.waitForExistence(timeout: 8) && done.isHittable
            if !opened { attach(app.screenshot(), named: "Native chrome after a tap on the measured Cast control") }
            XCTAssertTrue(opened, "One tap on visible Cast & Crew should show its native sheet.")
            for credit in initial.cast {
                let row = app.buttons["playback.castAndCrew.person.\(credit.id)"]
                XCTAssertTrue(row.waitForExistence(timeout: 5) && row.isHittable)
                XCTAssertTrue(row.label.contains(credit.name) && row.label.contains(credit.role), row.label)
            }
        }
        func cancelCast() {
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 6))
        }

        openCast()
        attach(app.screenshot(), named: "Native iPhone Cast same-name exact credits")
        let browsing = try await receipt()
        _ = try await waitForReport("Opening Cast must keep the original movie moving.", after: browsing.events.count) {
            exact($0) && $0.event == "progress" && $0.paused == false && ($0.ticks ?? 0) > 40_000_000
        }
        cancelCast()
        let beforePause = try await receipt()
        XCTAssertTrue(beforePause.castEvents.isEmpty)
        XCTAssertFalse(beforePause.events.dropFirst(initial.events.count).contains { exact($0) && $0.paused == true })
        PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
        let paused = try await waitForReport("Native Pause must pause the existing source.", after: beforePause.events.count) {
            exact($0) && $0.event == "progress" && $0.paused == true
        }
        openCast()
        cancelCast()
        let beforeResume = try await receipt()
        XCTAssertTrue(beforeResume.castEvents.isEmpty)
        XCTAssertEqual(beforeResume.events.last { exact($0) && $0.event == "progress" }?.ticks, paused.ticks)
        PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
        _ = try await waitForReport("Only native Play resumes after a paused Cast dismissal.", after: beforeResume.events.count) {
            exact($0) && $0.event == "progress" && $0.paused == false
        }
        openCast()

        let beforePerson = try await receipt()
        app.buttons["playback.castAndCrew.person.\(selected.id)"].tap()
        let back = app.buttons["playback.castAndCrew.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 8) && back.isHittable)
        if mode == "unavailable" {
            XCTAssertTrue(app.staticTexts["playback.castAndCrew.unavailable"].waitForExistence(timeout: 8))
            XCTAssertFalse(app.staticTexts["playback.castAndCrew.personName"].exists)
        } else {
            let name = app.staticTexts["playback.castAndCrew.personName"]
            XCTAssertTrue(name.waitForExistence(timeout: 8))
            XCTAssertEqual(name.label, selected.personName)
            XCTAssertTrue(app.staticTexts["playback.castAndCrew.appearances"].waitForExistence(timeout: 8))
            XCTAssertTrue(app.staticTexts[title].exists)
        }
        attach(app.screenshot(), named: "Native iPhone exact Person result \(mode)")
        let held = try await waitForReport("Choosing a person pauses the original authorized movie.", after: beforePerson.events.count) {
            exact($0) && $0.event == "progress" && $0.paused == true
        }
        let person = try await receipt()
        XCTAssertEqual(person.castEvents.map(\.id), [selected.id])
        XCTAssertEqual(person.castEvents.map(\.status), [mode == "unavailable" ? 403 : 200])
        XCTAssertTrue(person.castEvents.allSatisfy { $0.authorized && !$0.stopAccepted })
        XCTAssertEqual(person.castTitleReads, initial.castTitleReads)
        XCTAssertEqual(person.castAppearanceReads.map(\.id), mode == "unavailable" ? [] : [selected.id])
        XCTAssertTrue(person.castAppearanceReads.allSatisfy { $0.authorized && $0.status == 200 && !$0.stopAccepted })
        XCTAssertFalse(person.events.contains { $0.event == "stop" })

        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 8))
        verifyTransport(paused: true)
        attach(XCUIScreen.main.screenshot(), named: "Native paused original after Back from Person")
        let returned = try await receipt()
        XCTAssertEqual(returned.events.last { exact($0) && $0.event == "progress" }?.ticks, held.ticks)
        PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
        _ = try await waitForReport("Explicit native Play resumes the exact original session.", after: returned.events.count) {
            exact($0) && $0.event == "progress" && $0.paused == false && ($0.ticks ?? 0) >= (held.ticks ?? 0)
        }
        PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
        let beforeClose = try await receipt()
        await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true, scrollsToReturnedTitle: true)
        _ = try await waitForReport("One native Close must stop the exact original session.", after: beforeClose.events.count) {
            exact($0) && $0.event == "stop" && $0.status == 204
        }
        let final = try await receipt()
        XCTAssertEqual(final.events.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(final.events.filter { $0.event == "stop" }.count, 1)
        XCTAssertEqual(final.events.filter { $0.event == "negotiate" }.count, 1)
        XCTAssertEqual(final.events.filter { $0.event == "edl" && $0.item == item && $0.source == source && $0.status == 200 }.count, 1)
        XCTAssertTrue(final.events.contains { $0.event == "stream" && $0.item == item && $0.source == source
            && $0.authorized && [200, 206].contains($0.status) })
        XCTAssertFalse(final.events.contains { ["hls", "encoderRelease"].contains($0.event) })
        XCTAssertTrue(final.events.filter { ["start", "progress", "stop"].contains($0.event) }.allSatisfy(exact))
    }

    // Translates the pinned Episode and parent credits into the same-session mobile Person route.
    @MainActor
    func testStockIPhoneEpisodeCastPausesForTheExactInheritedPerson() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let supplied = fixture["MOONFIN_IPHONE_EPISODE_CAST_STOCK"],
              let mode = fixture["MOONFIN_IPHONE_EPISODE_CAST_MODE"], !mode.isEmpty else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Episode Cast fixture.")
        }
        continueAfterFailure = false

        struct Stock: Decodable {
            let series: String
            let season: String
            let episode: String
            let source: String
            let guest: String
            let director: String
            let seasonActor: String
            let seriesActor: String
        }
        struct Receipt: Decodable {
            struct ParentRead: Decodable {
                let parent: String
                let authorized: Bool
                let status: Int
            }
            struct PersonRead: Decodable {
                let id: String
                let status: Int
                let authorized: Bool
                let stopAccepted: Bool
            }
            let events: [SubtitleReport]
            let parentEvents: [ParentRead]
            let castEvents: [PersonRead]
            let castAppearanceReads: [PersonRead]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(supplied.utf8))

        func fixtureCall(_ path: String, method: String = "GET") async throws -> Data {
            var request = URLRequest(url: address.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func receipt() async throws -> Receipt {
            try await JSONDecoder().decode(Receipt.self, from: fixtureCall("state"))
        }
        func wait(_ message: String, file: StaticString = #filePath, line: UInt = #line,
                  until predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(19)
            var state = try await receipt()
            while !predicate(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), message, file: file, line: line)
            return state
        }

        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-autoplayNextEpisode", "NO"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockResultFromSearch("Episode Cast Stock Series", item: stock.series, in: app)
        for id in [stock.season, stock.episode] {
            let tile = app.buttons["catalog.item.\(id)"].firstMatch
            XCTAssertTrue(tile.waitForExistence(timeout: 10), app.debugDescription)
            tile.tap()
        }
        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        _ = try await fixtureCall("episode-cast-arm", method: "POST")
        openPlayback(in: app)

        let active = try await wait("The exact episode must start with stock Jellyfin.") {
            $0.events.contains { $0.event == "start" }
        }
        let start = try XCTUnwrap(active.events.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        func original(_ report: SubtitleReport) -> Bool {
            report.authorized && report.item == stock.episode && report.source == stock.source && report.session == session
        }
        XCTAssertTrue(original(start))
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.ticks, 40_000_000)

        let title = "Episode Cast Original"
        let cast = app.buttons["playback.castAndCrew.open"]
        let done = app.buttons["playback.castAndCrew.done"]
        let nativePlay = nativeTransport(in: app, paused: true).firstMatch
        let nativePause = nativeTransport(in: app, paused: false).firstMatch
        func acceptedStop(_ state: Receipt) -> Bool {
            state.events.contains { original($0) && $0.event == "stop" && $0.status == 204 }
        }
        if mode == "stale" {
            _ = try await wait("The authorized Season read is held during the original playback.") {
                $0.parentEvents.contains { $0.parent == "season" && $0.authorized && $0.status == 0 }
            }
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true, scrollsToReturnedTitle: true)
            _ = try await wait("Native Close stops the exact episode before the held response.", until: acceptedStop)
            _ = try await fixtureCall("episode-cast-parent-release", method: "POST")
            _ = try await wait("The held Season read returned after Close.") {
                $0.parentEvents.contains { $0.parent == "season" && $0.authorized && $0.status == 503 }
            }
            try await Task.sleep(for: .milliseconds(600))
            let detached = try await receipt()
            XCTAssertEqual(detached.parentEvents.map(\.parent), ["season", "season"])
            XCTAssertTrue(detached.castEvents.isEmpty && detached.castAppearanceReads.isEmpty)
            XCTAssertEqual(detached.events.filter { $0.event == "stop" }.count, 1)
            XCTAssertFalse(cast.exists)
            return
        }

        let usesSeries = ["fallback", "wrong-parent"].contains(mode)
        let chosen = usesSeries ? stock.seriesActor : stock.seasonActor
        let omitted = usesSeries ? stock.seasonActor : stock.seriesActor
        let role = usesSeries ? "Series Investigator" : "Season Captain"
        let name = usesSeries ? "Episode Cast Series Actor" : "Episode Cast Season Actor"

        func credit(_ id: String) -> XCUIElement { app.buttons["playback.castAndCrew.person.\(id)"] }
        func openCast() {
            if !cast.exists || !app.showsPlaybackControl(in: cast.frame) { tapPicture(in: app) }
            XCTAssertTrue(cast.waitForExistence(timeout: 4),
                          "The regular iPhone Jellyfin Episode player must offer Cast & Crew.")
            let frame = cast.frame
            XCTAssertTrue(app.showsPlaybackControl(in: frame))
            XCTAssertGreaterThanOrEqual(frame.width, 43.9)
            XCTAssertGreaterThanOrEqual(frame.height, 43.9)
            tap(frame, in: app)
            XCTAssertTrue(done.waitForExistence(timeout: 8) && done.isHittable)
            XCTAssertTrue(credit(stock.guest).label.contains("Visiting Analyst (Guest Star)"))
            XCTAssertTrue(credit(chosen).label.contains(role))
            XCTAssertTrue(credit(stock.director).label.contains("Episode Director"))
            XCTAssertFalse(credit(omitted).exists)
            XCTAssertLessThan(credit(stock.guest).frame.midY, credit(chosen).frame.midY)
            XCTAssertLessThan(credit(chosen).frame.midY, credit(stock.director).frame.midY)
        }

        openCast()
        attach(app.screenshot(), named: "Native Episode local and inherited credits \(mode)")
        let browsing = try await receipt()
        _ = try await wait("Browsing cast keeps the exact episode playing.") {
            $0.events.dropFirst(browsing.events.count).contains {
                original($0) && $0.event == "progress" && $0.paused == false && ($0.ticks ?? 0) > 40_000_000
            }
        }
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 6))
        let beforePerson = try await receipt()
        XCTAssertTrue(beforePerson.castEvents.isEmpty)
        XCTAssertFalse(beforePerson.events.dropFirst(active.events.count).contains { original($0) && $0.paused == true })
        openCast()
        credit(chosen).tap()
        let back = app.buttons["playback.castAndCrew.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 8) && back.isHittable)
        let heading = app.staticTexts["playback.castAndCrew.personName"]
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        XCTAssertEqual(heading.label, name)
        XCTAssertTrue(app.staticTexts["playback.castAndCrew.appearances"].waitForExistence(timeout: 8))
        attach(app.screenshot(), named: "Native Episode exact inherited Person \(mode)")

        let whileHeld = try await wait("Selecting the inherited person pauses the original episode.") {
            $0.events.dropFirst(beforePerson.events.count).contains { original($0) && $0.event == "progress" && $0.paused == true }
        }
        let held = try XCTUnwrap(whileHeld.events.last { original($0) && $0.event == "progress" && $0.paused == true }.flatMap(\.ticks))
        XCTAssertEqual(whileHeld.parentEvents.map(\.parent), usesSeries ? ["season", "series"] : ["season"])
        XCTAssertEqual(whileHeld.parentEvents.map(\.status), mode == "fallback" ? [503, 200] : usesSeries ? [200, 200] : [200])
        XCTAssertTrue(whileHeld.parentEvents.allSatisfy(\.authorized))
        XCTAssertEqual(whileHeld.castEvents.map(\.id), [chosen])
        XCTAssertEqual(whileHeld.castAppearanceReads.map(\.id), [chosen])
        XCTAssertTrue((whileHeld.castEvents + whileHeld.castAppearanceReads).allSatisfy {
            $0.authorized && $0.status == 200 && !$0.stopAccepted
        })
        XCTAssertFalse(whileHeld.events.contains { $0.event == "stop" })

        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 8))
        if !nativePlay.exists || !app.showsPlaybackControl(in: nativePlay.frame) { tapPicture(in: app) }
        XCTAssertTrue(nativePlay.waitForExistence(timeout: 7) && nativePlay.isHittable)
        XCTAssertTrue(app.showsPlaybackControl(in: nativePlay.frame))
        attach(XCUIScreen.main.screenshot(), named: "Native Episode still paused after Person Back \(mode)")
        let returned = try await receipt()
        XCTAssertEqual(returned.events.last { original($0) && $0.event == "progress" }?.ticks, held)
        PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
        _ = try await wait("Explicit native Play must resume the same exact original episode.") {
            $0.events.dropFirst(returned.events.count).contains {
                original($0) && $0.event == "progress" && $0.paused == false && ($0.ticks ?? 0) > held
            }
        }
        PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
        await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true, scrollsToReturnedTitle: true)
        let closed = try await wait("Native Close accepts one exact original episode Stop.", until: acceptedStop)
        XCTAssertEqual(closed.events.filter { $0.event == "negotiate" }.count, 1)
        XCTAssertEqual(closed.events.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(closed.events.filter { $0.event == "stop" }.count, 1)
        XCTAssertEqual(closed.events.filter { $0.event == "edl" && $0.item == stock.episode && $0.source == stock.source && $0.status == 200 }.count, 1)
        XCTAssertTrue(closed.events.contains {
            $0.event == "stream" && $0.item == stock.episode && $0.source == stock.source && $0.authorized && [200, 206].contains($0.status)
        })
        XCTAssertFalse(closed.events.contains { ["hls", "encoderRelease"].contains($0.event) })
        XCTAssertTrue(closed.events.filter { ["start", "progress", "stop"].contains($0.event) }.allSatisfy(original))
    }

    @MainActor
    func testStockIPhoneAutomaticNextUpHydratesOnlyTheActiveEpisodeCast() async throws {
        try await verifyStockIPhoneSuccessorCast(manual: false)
    }

    @MainActor
    func testStockIPhoneManualEpisodesPreservesTheConfirmedSuccessorCast() async throws {
        try await verifyStockIPhoneSuccessorCast(manual: true)
    }

    @MainActor
    private func verifyStockIPhoneSuccessorCast(manual: Bool) async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let supplied = fixture["MOONFIN_IPHONE_NEXT_UP_CAST_STOCK"],
              let mode = fixture["MOONFIN_IPHONE_NEXT_UP_CAST_MODE"], !mode.isEmpty, manual == (mode == "manual") else {
            throw XCTSkip("Run the matching disposable stock Jellyfin iPhone successor Cast fixture.")
        }
        continueAfterFailure = false

        struct Stock: Decodable {
            let series: String
            let season: String
            let episode: String
            let source: String
            let neighbor: String
            let neighborSource: String
            let guest: String
            let director: String
            let neighborGuest: String
            let neighborDirector: String
            let seasonActor: String
            let seriesActor: String
            let originalRuntime: Int64
        }
        struct Receipt: Decodable {
            struct CompactList: Decodable { let authorized: Bool; let hasPeople: Bool }
            struct EpisodeRead: Decodable {
                let item: String
                let status: Int
                let authorized: Bool
                let peopleRequested: Bool
                let oldStopAccepted: Bool
            }
            struct PersonRead: Decodable {
                let id: String
                let status: Int
                let authorized: Bool
            }
            let events: [SubtitleReport]
            let compactLists: [CompactList]
            let episodeReads: [EpisodeRead]
            let castEvents: [PersonRead]
            let castAppearanceReads: [PersonRead]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(supplied.utf8))
        func receipt(_ route: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func wait(_ message: String, for timeout: Duration = .seconds(19),
                  file: StaticString = #filePath, line: UInt = #line,
                  until predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            var current = try await receipt()
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                current = try await receipt()
            }
            XCTAssertTrue(predicate(current), message, file: file, line: line)
            return current
        }
        func hasSuccessorRead(_ state: Receipt) -> Bool {
            state.episodeReads.contains { $0.item == stock.neighbor } || state.events.contains { $0.item == stock.neighbor }
        }

        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        let automatic = !manual && mode != "play-next"
        let timeout = automatic ? 9 : 0
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-autoplayNextEpisode", automatic ? "YES" : "NO",
                               "-playback.nextUpTimeout", String(timeout * 1000),
                               "-playback.nextUpDisplay", "extended", "-playback.mediaSegmentCountdown", "both",
                               "-replace_skip_outro_with_next_up", "NO"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockResultFromSearch("Episode Cast Stock Series", item: stock.series, in: app)
        for id in [stock.season, stock.episode] {
            let tile = app.buttons["catalog.item.\(id)"].firstMatch
            XCTAssertTrue(tile.waitForExistence(timeout: 10), app.debugDescription)
            tile.tap()
        }
        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        openPlayback(in: app)

        let started = try await wait("The exact first Episode starts natively.") { $0.events.contains { $0.event == "start" } }
        let first = try XCTUnwrap(started.events.first { $0.event == "start" })
        let oldSession = try XCTUnwrap(first.session)
        func original(_ event: SubtitleReport) -> Bool {
            event.item == stock.episode && event.source == stock.source && event.session == oldSession && event.authorized
        }
        XCTAssertTrue(original(first))
        XCTAssertEqual(first.method, "DirectPlay")
        XCTAssertEqual(first.ticks, 40_000_000)
        _ = try await wait("The real stock episode listing contains the compact successor without People.") {
            $0.compactLists.contains { $0.authorized && !$0.hasPeople }
        }

        let nativePause = nativeTransport(in: app, paused: false).firstMatch
        let nativePlay = nativeTransport(in: app, paused: true).firstMatch
        let expectedStopTicks: Int64
        if manual {
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            let parentPaused = try await wait("Native Pause holds the exact original before the manual pick.") {
                $0.events.contains { original($0) && $0.event == "progress" && $0.paused == true }
            }
            expectedStopTicks = try XCTUnwrap(parentPaused.events.last {
                original($0) && $0.event == "progress" && $0.paused == true
            }?.ticks)
            XCTAssertLessThan(expectedStopTicks, stock.originalRuntime)
            let picker = app.buttons["playback.episodes.open"].firstMatch
            if !picker.exists || !app.showsPlaybackControl(in: picker.frame) { tapPicture(in: app) }
            XCTAssertTrue(picker.waitForExistence(timeout: 6))
            XCTAssertTrue(app.showsPlaybackControl(in: picker.frame))
            tap(picker.frame, in: app)
            let originalRow = app.buttons["playback.episodes.item." + stock.episode].firstMatch
            let successorRow = app.buttons["playback.episodes.item." + stock.neighbor].firstMatch
            XCTAssertTrue(originalRow.waitForExistence(timeout: 8))
            XCTAssertTrue(successorRow.waitForExistence(timeout: 8) && successorRow.isHittable)
            let browsing = try await receipt()
            XCTAssertFalse(hasSuccessorRead(browsing))
            XCTAssertFalse(browsing.events.contains { $0.event.hasPrefix("stop") })
            attach(app.screenshot(), named: "Native exact manual Episodes picker")
            successorRow.tap()
        } else {
            let timeline = app.buttons["playback.timeline.open"].firstMatch
            if !timeline.exists || !app.showsPlaybackControl(in: timeline.frame) { tapPicture(in: app) }
            XCTAssertTrue(timeline.waitForExistence(timeout: 6))
            tap(timeline.frame, in: app)
            let position = app.sliders["Playback Position"].firstMatch
            XCTAssertTrue(position.waitForExistence(timeout: 8))
            position.adjust(toNormalizedSliderPosition: 0.90)
            let jump = app.buttons["Jump to Position"].firstMatch
            XCTAssertTrue(jump.isHittable)
            jump.tap()
            XCTAssertTrue(position.waitForNonExistence(timeout: 8))
            let nearEnd = try await wait("Native Timeline seeks near the original source end.") {
                $0.events.contains { original($0) && $0.event == "progress" && ($0.ticks ?? 0) >= 850_000_000 }
            }
            if nearEnd.events.last(where: original)?.paused == true {
                PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
            }
            expectedStopTicks = stock.originalRuntime
        }
        let pending = try await wait("The selected route requests the exact original Stop.", for: .seconds(32)) {
            $0.events.contains { original($0) && $0.event == "stopPending" }
        }
        let oldStop = try XCTUnwrap(pending.events.first { original($0) && $0.event == "stopPending" })
        XCTAssertEqual(oldStop.ticks, expectedStopTicks)
        if !manual {
            XCTAssertFalse(hasSuccessorRead(pending))
            let next = app.buttons["playback.next-up.play"].firstMatch
            XCTAssertTrue(next.waitForExistence(timeout: 8))
            XCTAssertTrue(next.label.contains("Episode Cast Neighbor") || app.staticTexts["Episode Cast Neighbor"].exists)
            if automatic {
                let timer = app.descendants(matching: .any)["playback.next-up.countdown"].firstMatch
                XCTAssertTrue(timer.waitForExistence(timeout: 5))
                let remaining = try XCTUnwrap(timer.label.split(separator: ":").last.flatMap { Int($0) })
                XCTAssertTrue((1...timeout).contains(remaining))
                try await Task.sleep(for: .seconds(remaining) + .milliseconds(900))
            } else {
                next.tap()
            }
        }
        let held = try await receipt()
        XCTAssertFalse(held.events.contains { $0.event == "stop" || $0.item == stock.neighbor })
        if manual {
            let confirmed = held.episodeReads.filter { $0.item == stock.neighbor }
            XCTAssertEqual(confirmed.count, 1)
            XCTAssertTrue(confirmed.allSatisfy { $0.authorized && $0.peopleRequested && $0.status == 200 && !$0.oldStopAccepted })
            XCTAssertFalse(app.buttons["playback.next-up.play"].exists)
        } else {
            XCTAssertFalse(hasSuccessorRead(held))
        }
        _ = try await receipt("release", method: "POST")
        if mode == "refused" {
            _ = try await wait("The refusal arrives for the exact original Stop.") {
                $0.events.contains { original($0) && $0.event == "stop" && $0.status == 409 }
            }
            let alert = app.alerts["Playback Unavailable"].firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 8))
            alert.buttons["Close Player"].tap()
            XCTAssertTrue(app.buttons["detail.play"].firstMatch.waitForExistence(timeout: 8))
            let refused = try await receipt()
            XCTAssertFalse(hasSuccessorRead(refused))
            XCTAssertTrue(refused.castEvents.isEmpty && refused.castAppearanceReads.isEmpty)
            XCTAssertEqual(refused.events.filter { $0.event == "start" }.map(\.session), [oldSession])
            return
        }

        let advanced = try await wait("The same authorized stock queue must play the exact successor after accepted Stop.") {
            $0.events.contains { $0.item == stock.neighbor && $0.event == "start" }
        }
        let stopIndex = try XCTUnwrap(advanced.events.firstIndex { original($0) && $0.event == "stop" && $0.status == 204 })
        let startIndex = try XCTUnwrap(advanced.events.firstIndex { $0.item == stock.neighbor && $0.event == "start" })
        XCTAssertLessThan(stopIndex, startIndex)
        let successor = advanced.events[startIndex]
        let successorSession = try XCTUnwrap(successor.session)
        XCTAssertNotEqual(successorSession, oldSession)
        func exactSuccessor(_ event: SubtitleReport) -> Bool {
            event.authorized && event.item == stock.neighbor && event.source == stock.neighborSource
                && event.session == successorSession
        }
        XCTAssertTrue(exactSuccessor(successor))
        XCTAssertEqual(successor.ticks, 90_000_000)
        XCTAssertEqual(successor.method, "DirectPlay")

        let cast = app.buttons["playback.castAndCrew.open"].firstMatch
        if !cast.exists || !app.showsPlaybackControl(in: cast.frame) { tapPicture(in: app) }
        XCTAssertTrue(cast.waitForExistence(timeout: 8), "The active successor must offer native Cast & Crew.")
        XCTAssertTrue(app.showsPlaybackControl(in: cast.frame))
        tap(cast.frame, in: app)
        XCTAssertTrue(app.buttons["playback.castAndCrew.done"].waitForExistence(timeout: 8))
        func credit(_ id: String) -> XCUIElement { app.buttons["playback.castAndCrew.person.\(id)"].firstMatch }
        let deniedCredits = mode == "denied-credits"
        let selectedPerson = deniedCredits ? stock.seasonActor : stock.neighborGuest
        let selectedCredit = credit(selectedPerson)
        XCTAssertTrue(selectedCredit.waitForExistence(timeout: 5),
                      deniedCredits ? "Authorized inherited Cast should remain when the active Episode read is denied."
                                    : "The active successor must show its exact Episode credits.")
        if deniedCredits {
            XCTAssertTrue(selectedCredit.label.contains("Season Captain"))
            XCTAssertFalse(credit(stock.neighborGuest).exists)
            XCTAssertFalse(credit(stock.neighborDirector).exists)
        } else {
            XCTAssertTrue(selectedCredit.label.contains("Successor Engineer"))
            XCTAssertTrue(credit(stock.neighborDirector).label.contains("Episode Director"))
        }
        XCTAssertTrue(credit(stock.seasonActor).exists)
        XCTAssertTrue(credit(stock.guest).label.contains("Parent role must not replace the episode role"))
        XCTAssertFalse(credit(stock.guest).label.contains("Visiting Analyst"))
        XCTAssertFalse(credit(stock.director).exists)
        XCTAssertFalse(credit(stock.seriesActor).exists)
        attach(app.screenshot(), named: "Native current successor Episode credits")
        let choosing = try await receipt()
        selectedCredit.tap()
        let back = app.buttons["playback.castAndCrew.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        let heading = app.staticTexts["playback.castAndCrew.personName"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        XCTAssertEqual(heading.label, deniedCredits ? "Episode Cast Season Actor" : "Episode Cast Successor Guest")
        XCTAssertTrue(app.staticTexts["playback.castAndCrew.appearances"].waitForExistence(timeout: 8))
        attach(app.screenshot(), named: "Native exact successor Person")
        let paused = try await wait("Selecting the exact Person pauses the current successor.") {
            $0.events.dropFirst(choosing.events.count).contains {
                exactSuccessor($0) && $0.event == "progress" && $0.paused == true
            }
        }
        let heldPosition = try XCTUnwrap(paused.events.last {
            exactSuccessor($0) && $0.event == "progress" && $0.paused == true
        }?.ticks)
        let successorReads = paused.episodeReads.filter { $0.item == stock.neighbor }
        XCTAssertTrue(successorReads.allSatisfy { $0.authorized })
        XCTAssertTrue(successorReads.filter { !$0.peopleRequested }.allSatisfy { $0.oldStopAccepted })
        let creditReads = successorReads.filter(\.peopleRequested)
        XCTAssertEqual(creditReads.count, 1)
        XCTAssertTrue(creditReads.allSatisfy { $0.status == (deniedCredits ? 403 : 200) && $0.oldStopAccepted == !manual })
        XCTAssertEqual(paused.castEvents.map(\.id), [selectedPerson])
        XCTAssertEqual(paused.castAppearanceReads.map(\.id), [selectedPerson])
        XCTAssertTrue((paused.castEvents + paused.castAppearanceReads).allSatisfy { $0.authorized && $0.status == 200 })
        XCTAssertFalse(paused.events.contains { exactSuccessor($0) && $0.event == "stop" })

        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 8))
        if !nativePlay.exists || !app.showsPlaybackControl(in: nativePlay.frame) { tapPicture(in: app) }
        XCTAssertTrue(nativePlay.waitForExistence(timeout: 8))
        XCTAssertTrue(app.showsPlaybackControl(in: nativePlay.frame))
        attach(XCUIScreen.main.screenshot(), named: "Native successor stays paused after Person Back")
        let returned = try await receipt()
        XCTAssertEqual(returned.events.last { exactSuccessor($0) && $0.event == "progress" }?.ticks, heldPosition)
        PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
        _ = try await wait("Explicit native Play resumes the same successor.") {
            $0.events.dropFirst(returned.events.count).contains {
                exactSuccessor($0) && $0.event == "progress" && $0.paused == false && ($0.ticks ?? 0) > heldPosition
            }
        }
        PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
        await closeNativePlayer(in: app, returningTo: "Episode Cast Original", checksClosePixels: true, scrollsToReturnedTitle: true)
        let closed = try await wait("Native Close accepts one exact successor Stop.") {
            $0.events.contains { exactSuccessor($0) && $0.event == "stop" && $0.status == 204 }
        }
        XCTAssertEqual(closed.events.filter { $0.event == "start" }.map(\.session), [oldSession, successorSession])
        XCTAssertEqual(closed.events.filter { $0.event == "stop" }.map(\.session), [oldSession, successorSession])
        XCTAssertEqual(closed.events.filter { $0.event == "negotiate" }.map(\.item), [stock.episode, stock.neighbor])
        XCTAssertTrue(closed.events.contains {
            $0.event == "edl" && $0.item == stock.neighbor && $0.source == stock.neighborSource && $0.authorized && $0.status == 200
        })
        XCTAssertTrue(closed.events.contains {
            $0.event == "stream" && $0.item == stock.neighbor && $0.source == stock.neighborSource
                && $0.authorized && [200, 206].contains($0.status)
        })
        XCTAssertFalse(closed.events.contains { ["hls", "encoderRelease"].contains($0.event) })
    }

    @MainActor
    func testStockIPhoneFavoritesOnlyTheActiveEpisode() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let supplied = fixture["MOONFIN_IPHONE_NEXT_UP_CAST_STOCK"],
              let mode = fixture["MOONFIN_IPHONE_EPISODE_FAVORITE"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Episode Favorite fixture.")
        }
        continueAfterFailure = false

        struct Stock: Decodable {
            let series: String
            let season: String
            let episode: String
            let source: String
            let neighbor: String
            let neighborSource: String
        }
        struct Receipt: Decodable {
            struct Compact: Decodable {
                let authorized: Bool
                let stockFavorite: Bool?
                let deliveredFavorite: Bool?
            }
            struct Write: Decodable {
                let kind: String
                let item: String
                let authorized: Bool
                let active: Bool
                let status: Int
            }
            struct Read: Decodable {
                let item: String
                let authorized: Bool
                let oldStopAccepted: Bool
            }
            let events: [SubtitleReport]
            let compactFavorites: [Compact]
            let favoriteWrites: [Write]
            let favoriteReads: [Read]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(supplied.utf8))
        func request(_ route: String, method: String = "GET") async throws -> Data {
            var request = URLRequest(url: address.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func receipt() async throws -> Receipt {
            try await JSONDecoder().decode(Receipt.self, from: request("state"))
        }
        func wait(_ message: String, timeout: Duration = .seconds(18),
                  file: StaticString = #filePath, line: UInt = #line,
                  until test: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            var current = try await receipt()
            while !test(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                current = try await receipt()
            }
            XCTAssertTrue(test(current), message, file: file, line: line)
            return current
        }
        func stockState(episode: Bool = false, neighbor: Bool = true) async throws {
            let states = try await JSONDecoder().decode([String: [String: Bool]].self, from: request("episode-favorites"))
            XCTAssertEqual(states["owner"], ["episode": episode, "neighbor": neighbor, "season": false, "series": true])
            XCTAssertEqual(states["peer"], ["episode": true, "neighbor": false, "season": true, "series": false])
        }

        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-autoplayNextEpisode", mode == "automatic" ? "YES" : "NO",
                               "-playback.nextUpTimeout", "9000", "-playback.nextUpDisplay", "extended",
                               "-playback.mediaSegmentCountdown", "both", "-replace_skip_outro_with_next_up", "NO"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockResultFromSearch("Episode Cast Stock Series", item: stock.series, in: app)
        for id in [stock.season, stock.episode] {
            let tile = app.buttons["catalog.item.\(id)"].firstMatch
            XCTAssertTrue(tile.waitForExistence(timeout: 10))
            tile.tap()
        }
        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        try await stockState()
        openPlayback(in: app)

        let started = try await wait("The original Episode starts at its authored EDL source time.") {
            $0.events.contains { $0.event == "start" && $0.item == stock.episode }
        }
        let first = try XCTUnwrap(started.events.first { $0.event == "start" })
        let oldSession = try XCTUnwrap(first.session)
        func original(_ event: SubtitleReport) -> Bool {
            event.authorized && event.item == stock.episode && event.source == stock.source && event.session == oldSession
        }
        XCTAssertTrue(original(first))
        XCTAssertEqual(first.ticks, 40_000_000)
        XCTAssertEqual(first.method, "DirectPlay")

        let nativePause = nativeTransport(in: app, paused: false).firstMatch
        let nativePlay = nativeTransport(in: app, paused: true).firstMatch
        if mode == "automatic" {
            _ = try await wait("The thin queued successor arrives with its Favorite field omitted.") {
                $0.compactFavorites.contains { $0.authorized && $0.stockFavorite == true && $0.deliveredFavorite == nil }
            }
            let timeline = app.buttons["playback.timeline.open"].firstMatch
            if !timeline.exists || !app.showsPlaybackControl(in: timeline.frame) { tapPicture(in: app) }
            XCTAssertTrue(timeline.waitForExistence(timeout: 6))
            tap(timeline.frame, in: app)
            let position = app.sliders["Playback Position"].firstMatch
            XCTAssertTrue(position.waitForExistence(timeout: 8))
            position.adjust(toNormalizedSliderPosition: 0.90)
            let jump = app.buttons["Jump to Position"].firstMatch
            XCTAssertTrue(jump.isHittable)
            jump.tap()
            let nearEnd = try await wait("The first Episode advances to the end of its original source.") {
                $0.events.contains { original($0) && $0.event == "progress" && ($0.ticks ?? 0) >= 850_000_000 }
            }
            if nearEnd.events.last(where: original)?.paused == true {
                PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
            }
        } else if mode == "manual" {
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            let picker = app.buttons["playback.episodes.open"].firstMatch
            if !picker.exists || !app.showsPlaybackControl(in: picker.frame) { tapPicture(in: app) }
            XCTAssertTrue(picker.waitForExistence(timeout: 6))
            tap(picker.frame, in: app)
            let row = app.buttons["playback.episodes.item." + stock.neighbor].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 8) && row.isHittable)
            row.tap()
        }

        var active = first
        if mode != "current" {
            _ = try await wait("The active original Episode requests its exact Stop.", timeout: .seconds(32)) {
                $0.events.contains { original($0) && $0.event == "stopPending" }
            }
            if mode == "automatic" {
                let timer = app.descendants(matching: .any)["playback.next-up.countdown"].firstMatch
                XCTAssertTrue(timer.waitForExistence(timeout: 5))
                let remaining = try XCTUnwrap(timer.label.split(separator: ":").last.flatMap { Int($0) })
                XCTAssertTrue((1...9).contains(remaining))
                try await Task.sleep(for: .seconds(remaining) + .milliseconds(900))
            }
            let held = try await receipt()
            XCTAssertTrue(held.favoriteWrites.isEmpty && held.favoriteReads.isEmpty)
            XCTAssertFalse(held.events.contains { $0.item == stock.neighbor || $0.event == "stop" })
            try await stockState()
            _ = try await request("release", method: "POST")
            let advanced = try await wait("The exact authorized successor starts after the original Stop.") {
                $0.events.contains { $0.event == "start" && $0.item == stock.neighbor }
            }
            let oldStop = try XCTUnwrap(advanced.events.firstIndex { original($0) && $0.event == "stop" && $0.status == 204 })
            let newStart = try XCTUnwrap(advanced.events.firstIndex { $0.event == "start" && $0.item == stock.neighbor })
            XCTAssertLessThan(oldStop, newStart)
            active = advanced.events[newStart]
            XCTAssertTrue(active.authorized)
            XCTAssertEqual(active.source, stock.neighborSource)
            XCTAssertNotEqual(active.session, oldSession)
            XCTAssertEqual(active.ticks, 90_000_000)
            XCTAssertEqual(active.method, "DirectPlay")
        }
        let session = try XCTUnwrap(active.session)
        func exact(_ event: SubtitleReport) -> Bool {
            event.authorized && event.item == active.item && event.source == active.source && event.session == session
        }
        let initiallyFavorite = mode != "current"
        let favorite = app.buttons["playback.favorite.toggle"].firstMatch
        func revealFavorite(_ enabled: Bool) {
            let label = enabled ? "Remove from Favorites" : "Add to Favorites"
            if !favorite.exists || !app.showsPlaybackControl(in: favorite.frame) { tapPicture(in: app) }
            XCTAssertTrue(favorite.waitForExistence(timeout: 7),
                          "The regular iPhone Jellyfin player must offer Favorite for its active Episode.")
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                favorite.exists && favorite.isEnabled && favorite.label == label
                    && app.showsPlaybackControl(in: favorite.frame)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 6), .completed,
                           "The active Episode must show its original viewer's exact Favorite state.")
            XCTAssertGreaterThanOrEqual(favorite.frame.width, 43.9)
            XCTAssertGreaterThanOrEqual(favorite.frame.height, 43.9)
        }
        revealFavorite(initiallyFavorite)
        PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
        _ = try await wait("Native Pause holds the same active Episode.") {
            $0.events.contains { exact($0) && $0.event == "progress" && $0.paused == true }
        }
        revealFavorite(initiallyFavorite)
        attach(app.screenshot(), named: "Native exact Episode Favorite before action \(mode)")
        let beforeWrite = try await receipt()
        XCTAssertTrue(beforeWrite.favoriteWrites.isEmpty)
        if mode == "automatic" {
            XCTAssertEqual(beforeWrite.favoriteReads.map(\.item), [stock.neighbor])
            XCTAssertTrue(beforeWrite.favoriteReads.allSatisfy { $0.authorized && $0.oldStopAccepted })
        }
        for (index, expected) in [!initiallyFavorite, initiallyFavorite].enumerated() {
            tap(favorite.frame, in: app)
            let changed = try await wait("The active Episode confirms exactly one deliberate Favorite change.") {
                $0.favoriteWrites.count == index + 1
            }
            let write = try XCTUnwrap(changed.favoriteWrites.last)
            XCTAssertEqual(write.item, active.item)
            XCTAssertEqual(write.kind, expected ? "add" : "remove")
            XCTAssertTrue(write.active && write.authorized && (200..<300).contains(write.status))
            if mode == "current" { try await stockState(episode: expected) }
            else { try await stockState(neighbor: expected) }
            revealFavorite(expected)
        }

        let beforeSeek = try await receipt()
        let paused = try XCTUnwrap(beforeSeek.events.last { exact($0) && $0.event == "progress" && $0.paused == true }?.ticks)
        let timeline = app.buttons["playback.timeline.open"].firstMatch
        if !timeline.exists || !app.showsPlaybackControl(in: timeline.frame) { tapPicture(in: app) }
        XCTAssertTrue(timeline.waitForExistence(timeout: 6))
        tap(timeline.frame, in: app)
        let position = app.sliders["Playback Position"].firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 8))
        position.adjust(toNormalizedSliderPosition: 0.58)
        let jump = app.buttons["Jump to Position"].firstMatch
        XCTAssertTrue(jump.isHittable)
        jump.tap()
        XCTAssertTrue(jump.waitForNonExistence(timeout: 8))
        let sought = try await wait("The native Timeline seeks on the same original Episode.") {
            $0.events.dropFirst(beforeSeek.events.count).contains {
                exact($0) && $0.event == "progress" && $0.paused == true && ($0.ticks ?? 0) > paused + 100_000_000
            }
        }
        PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
        _ = try await wait("Explicit Play resumes the active Episode after its native seek.") {
            $0.events.dropFirst(sought.events.count).contains {
                exact($0) && $0.event == "progress" && $0.paused == false && ($0.ticks ?? 0) > paused + 100_000_000
            }
        }
        PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
        await closeNativePlayer(in: app, returningTo: "Episode Cast Original", checksClosePixels: true, scrollsToReturnedTitle: true)
        let closed = try await wait("One Native Close stops the exact active Episode.") {
            $0.events.contains { exact($0) && $0.event == "stop" && $0.status == 204 }
        }
        let sessions = mode == "current" ? [session] : [oldSession, session]
        XCTAssertEqual(closed.events.filter { $0.event == "start" }.compactMap(\.session), sessions)
        XCTAssertEqual(closed.events.filter { $0.event == "stop" }.compactMap(\.session), sessions)
        XCTAssertEqual(closed.events.filter { $0.event == "negotiate" }.map(\.item),
                       mode == "current" ? [stock.episode] : [stock.episode, stock.neighbor])
        XCTAssertEqual(closed.favoriteWrites.count, 2)
        XCTAssertTrue(closed.events.contains {
            $0.event == "edl" && $0.item == active.item && $0.source == active.source && $0.authorized && $0.status == 200
        })
        XCTAssertTrue(closed.events.contains {
            $0.event == "stream" && $0.item == active.item && $0.source == active.source && $0.authorized && $0.status == 206
        })
        XCTAssertFalse(closed.events.contains { ["hls", "encoderRelease"].contains($0.event) })
        try await stockState()
    }

    // The mobile favorite action targets the playing Jellyfin item, even when its source is a different ID.
    @MainActor
    func testStockJellyfinIPhoneFavoritesOnlyTheActiveMovie() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let mode = fixture["MOONFIN_IPHONE_PLAYER_FAVORITE"], !mode.isEmpty,
              let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let item = fixture["MOONFIN_TV_PLAYBACK_INFO_ITEM"], let source = fixture["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let edition = fixture["MOONFIN_TV_PLAYBACK_INFO_CUT"], !edition.isEmpty,
              let duplicate = fixture["MOONFIN_IPHONE_FAVORITE_SAME_NAME"], !duplicate.isEmpty else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Movie Favorite fixture.")
        }
        continueAfterFailure = false

        struct Receipt: Decodable {
            struct Favorite: Decodable {
                let kind: String
                let item: String
                let exact: Bool
                let authorized: Bool
                let status: Int
            }
            struct Standalone: Decodable {
                let alternate: String
            }
            let events: [SubtitleReport]
            let favoriteEvents: [Favorite]
            let standalone: Standalone
        }
        struct FavoriteState: Decodable, Equatable {
            let viewer: Bool
            let peer: Bool
            let duplicateViewer: Bool
            let duplicatePeer: Bool
        }
        func request(_ route: String, method: String = "GET") async throws -> Data {
            var request = URLRequest(url: address.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func receipt() async throws -> Receipt {
            try await JSONDecoder().decode(Receipt.self, from: request("state"))
        }
        func assertStock(_ favorite: Bool) async throws {
            let stock = try await JSONDecoder().decode(FavoriteState.self, from: request("favorite/stock"))
            XCTAssertEqual(stock, FavoriteState(viewer: favorite, peer: true, duplicateViewer: true, duplicatePeer: false))
        }
        func waitForReport(_ message: String, after count: Int = 0, file: StaticString = #filePath,
                           line: UInt = #line, matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
            let deadline = ContinuousClock.now + .seconds(18)
            var events = try await receipt().events
            while !events.dropFirst(count).contains(where: predicate), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                events = try await receipt().events
            }
            return try XCTUnwrap(events.dropFirst(count).first(where: predicate), message, file: file, line: line)
        }
        func waitForFavorite(_ kinds: [String], after count: Int) async throws -> [Receipt.Favorite] {
            let deadline = ContinuousClock.now + .seconds(12)
            var events = Array(try await receipt().favoriteEvents.dropFirst(count))
            while events.count < kinds.count, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                events = Array(try await receipt().favoriteEvents.dropFirst(count))
            }
            XCTAssertEqual(events.map(\.kind), kinds)
            XCTAssertTrue(events.allSatisfy { $0.exact && $0.authorized && $0.item == item })
            return events
        }

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        let title = "Playback Diagnostics Fixture"
        openStockTab("Search", in: app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6))
        search.tap()
        search.typeText(title)
        let titleButton = app.buttons["catalog.item.\(item)"].firstMatch
        let duplicateButton = app.buttons["catalog.item.\(duplicate)"].firstMatch
        XCTAssertTrue(titleButton.waitForExistence(timeout: 10) && duplicateButton.waitForExistence(timeout: 10))
        XCTAssertTrue(titleButton.label.contains(title) && duplicateButton.label.contains(title))
        XCTAssertNotEqual(item, duplicate)
        XCTAssertNotEqual(item, source, "The selected edition must have a separate stock MediaSource ID.")
        titleButton.tap()
        let version = app.buttons["detail.version"].firstMatch
        for _ in 0..<4 where !version.isHittable { app.swipeUp() }
        XCTAssertTrue(version.isHittable)
        version.tap()
        let cut = app.buttons[edition].firstMatch
        XCTAssertTrue(cut.waitForExistence(timeout: 8))
        cut.tap()
        let selectedCut = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", edition, edition),
            object: version)
        XCTAssertEqual(XCTWaiter.wait(for: [selectedCut], timeout: 6), .completed)
        for _ in 0..<6 where !app.buttons["detail.play"].firstMatch.isHittable { app.swipeDown() }
        _ = try await request("favorite/arm", method: "POST")
        try await assertStock(false)
        openPlayback(in: app)

        let start = try await waitForReport("Stock selected edition did not start.") { $0.event == "start" }
        let session = try XCTUnwrap(start.session)
        func exact(_ report: SubtitleReport) -> Bool {
            report.item == item && report.source == source && report.session == session && report.authorized
        }
        XCTAssertTrue(exact(start))
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.ticks, 40_000_000)
        let favorite = app.buttons["playback.favorite.toggle"].firstMatch
        let nativePause = nativeTransport(in: app, paused: false).firstMatch
        let nativePlay = nativeTransport(in: app, paused: true).firstMatch
        let add = "Add to Favorites"
        let remove = "Remove from Favorites"

        func revealFavorite(_ label: String) {
            if !favorite.exists || !app.showsPlaybackControl(in: favorite.frame) { tapPicture(in: app) }
            XCTAssertTrue(favorite.waitForExistence(timeout: 5),
                          "The regular iPhone Jellyfin Movie player must offer its Favorite action.")
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                favorite.exists && favorite.label == label && favorite.isEnabled
                    && app.showsPlaybackControl(in: favorite.frame)
            }, object: nil)
            let result = XCTWaiter.wait(for: [visible], timeout: 5)
            if result != .completed { attach(app.screenshot(), named: "iPhone Movie Favorite target") }
            XCTAssertEqual(result, .completed)
            XCTAssertTrue(app.frame.contains(favorite.frame))
            XCTAssertGreaterThanOrEqual(favorite.frame.width, 43.9)
            XCTAssertGreaterThanOrEqual(favorite.frame.height, 43.9)
        }

        revealFavorite(add)
        let beforePause = try await receipt()
        XCTAssertTrue(beforePause.favoriteEvents.allSatisfy { $0.kind == "read" })
        PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
        _ = try await waitForReport("Native Pause holds the original selected edition.", after: beforePause.events.count) {
            exact($0) && $0.event == "progress" && $0.paused == true
        }
        revealFavorite(add)
        attach(app.screenshot(), named: "Visible native iPhone Add to Favorites")
        let initial = try await receipt()
        XCTAssertTrue(initial.favoriteEvents.allSatisfy { $0.kind == "read" })
        let cursor = initial.favoriteEvents.count
        if mode == "stale" { _ = try await request("favorite/hold", method: "POST") }
        tap(favorite.frame, in: app)

        if mode == "stale" || mode == "accepted-close" {
            if mode == "stale" {
                let held = try await waitForFavorite(["readHeld"], after: cursor)
                XCTAssertEqual(held.map(\.status), [0])
            } else {
                let accepted = try await waitForFavorite(["read", "favorite"], after: cursor)
                XCTAssertTrue(accepted.allSatisfy { (200..<300).contains($0.status) })
                try await assertStock(true)
            }
            await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true, scrollsToReturnedTitle: true)
            _ = try await waitForReport("Closing retires the original authorized playback while the Favorite response is held.") {
                exact($0) && $0.event == "stop" && $0.status == 204
            }
            _ = try await request("release", method: "POST")
            if mode == "stale" {
                let released = try await waitForFavorite(["readHeld", "read"], after: cursor)
                XCTAssertEqual(released.map(\.status), [0, 200])
            }
            try await Task.sleep(for: .milliseconds(350))
        } else {
            if mode == "refused" {
                let refused = try await waitForFavorite(["read", "favorite"], after: cursor)
                XCTAssertEqual(refused.map(\.status), [200, 409])
            } else {
                let selected = try await waitForFavorite(["read", "favorite", "read"], after: cursor)
                XCTAssertTrue(selected.allSatisfy { (200..<300).contains($0.status) })
                try await assertStock(true)
                revealFavorite(remove)
                attach(app.screenshot(), named: "Visible native iPhone Remove from Favorites")
                tap(favorite.frame, in: app)
                let removed = try await waitForFavorite(["read", "unfavorite", "read"], after: cursor + 3)
                XCTAssertTrue(removed.allSatisfy { (200..<300).contains($0.status) })
            }
            revealFavorite(add)
            let beforeSeek = try await receipt()
            let paused = try XCTUnwrap(beforeSeek.events.last { $0.event == "progress" })
            XCTAssertTrue(exact(paused) && paused.paused == true && (paused.ticks ?? Int64.max) < 340_000_000)
            let scrubber = app.sliders.matching(NSPredicate(
                format: "NOT (identifier IN %@ OR label == %@)",
                ["playback.videoTimeline.slider", "Volume Slider"], "Volume Slider"
            )).firstMatch
            XCTAssertTrue(scrubber.waitForExistence(timeout: 8) && scrubber.isHittable,
                          "The visible AVKit seek control should be separate from system volume.")
            scrubber.adjust(toNormalizedSliderPosition: 0.87)
            let seek = try await waitForReport("The AVKit scrubber seeks within the selected source beyond the EDL cut.",
                                               after: beforeSeek.events.count) {
                exact($0) && $0.event == "progress" && $0.paused == true
                    && (380_000_000...930_000_000).contains($0.ticks ?? 0)
            }
            PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
            _ = try await waitForReport("Native Play resumes the same source after the seek.", after: beforeSeek.events.count) {
                exact($0) && $0.event == "progress" && $0.paused == false && ($0.ticks ?? 0) > (seek.ticks ?? 0)
            }
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true, scrollsToReturnedTitle: true)
            _ = try await waitForReport("Native Close must stop the exact original Jellyfin session once.") {
                exact($0) && $0.event == "stop" && $0.status == 204
            }
        }
        let ended = try await receipt()
        let changes = ended.favoriteEvents.filter { $0.kind == "favorite" || $0.kind == "unfavorite" }
        XCTAssertEqual(changes.map(\.kind), mode == "toggle" ? ["favorite", "unfavorite"] : mode == "stale" ? [] : ["favorite"])
        XCTAssertEqual(ended.events.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(ended.events.filter { $0.event == "negotiate" }.count, 1)
        XCTAssertEqual(ended.events.filter { $0.event == "stop" }.count, 1)
        XCTAssertTrue(ended.events.filter { ["start", "progress", "stop"].contains($0.event) }.allSatisfy(exact))
        XCTAssertTrue(ended.events.contains { $0.event == "stream" && $0.source == source && $0.status == 206 })
        XCTAssertFalse(ended.events.contains { $0.source == ended.standalone.alternate || $0.item == duplicate
                                              || ["hls", "encoderRelease"].contains($0.event) })
        try await assertStock(mode == "accepted-close")
    }

    private struct SubtitleReport: Decodable {
        let event: String
        let item: String
        let source: String?
        let session: String?
        let ticks: Int64?
        let observedAt: Double?
        let paused: Bool?
        let method: String?
        let status: Int
        let authorized: Bool
        let subtitleIndex: Int?
        let captionViewer: String?
        let editionSources: [String]?
        let requestedSubtitleIndex: Int?
        let requestedAudioIndex: Int?
        let allowsDirectPlay: Bool?
        let hlsSubtitleIndex: Int?
        let hlsSubtitleMethod: String?
        let hlsAudioIndex: Int?
        let reportedContainer: String?
        let bitrate: Int?
        let videoBitrate: Int?
    }

    @MainActor
    private func stockSubtitleReports(address: URL, key: String, route: String = "state",
                                      method: String = "GET") async throws -> [SubtitleReport] {
        struct Receipt: Decodable { let events: [SubtitleReport] }
        var request = URLRequest(url: address.appending(path: "fixture/" + route))
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(Receipt.self, from: data).events
    }

    // Translates external_pgs_subtitles_test.dart using the real PGS colors and selected playing edition.
    @MainActor
    func testStockJellyfinIPhoneSelectsExternalPGSOnTheDirectPlaySource() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let supplied = fixture["MOONFIN_IPHONE_EXTERNAL_PGS"], !supplied.isEmpty,
              let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let item = fixture["MOONFIN_TV_PLAYBACK_INFO_ITEM"], let source = fixture["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let edition = fixture["MOONFIN_TV_PLAYBACK_INFO_CUT"], !edition.isEmpty else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone external PGS fixture.")
        }
        continueAfterFailure = false
        struct StockTracks: Decodable {
            let bitmap: Int
            let bitmapName: String
            let secondary: Int
            let secondaryName: String
        }
        let tracks = try JSONDecoder().decode(StockTracks.self, from: Data(supplied.utf8))

        func reports() async throws -> [SubtitleReport] {
            try await stockSubtitleReports(address: address, key: key)
        }
        func waitForReport(after count: Int = 0, file: StaticString = #filePath, line: UInt = #line,
                           matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
            let deadline = ContinuousClock.now + .seconds(15)
            var events = try await reports()
            while !events.dropFirst(count).contains(where: predicate), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                events = try await reports()
            }
            return try XCTUnwrap(events.dropFirst(count).first(where: predicate),
                                 "Stock Jellyfin did not receive the expected report.", file: file, line: line)
        }

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        let title = "Playback Diagnostics Fixture"
        openStockResultFromSearch(title, item: item, in: app)
        let version = app.buttons["detail.version"].firstMatch
        for _ in 0..<4 where !version.isHittable { app.swipeUp() }
        XCTAssertTrue(version.isHittable, app.debugDescription)
        version.tap()
        let cut = app.buttons[edition].firstMatch
        XCTAssertTrue(cut.waitForExistence(timeout: 8), app.debugDescription)
        cut.tap()
        let selectedCut = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", edition, edition),
            object: version)
        XCTAssertEqual(XCTWaiter.wait(for: [selectedCut], timeout: 6), .completed)
        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        openPlayback(in: app)

        let nativePause = nativeTransport(in: app, paused: false).firstMatch
        let nativePlay = nativeTransport(in: app, paused: true).firstMatch
        PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
        XCTAssertTrue(nativePlay.isHittable, app.debugDescription)
        let start = try await waitForReport { $0.event == "start" }
        XCTAssertFalse(app.buttons["playback.castAndCrew.open"].exists, "A Movie with no stock cast must omit the Cast action.")
        let session = try XCTUnwrap(start.session)
        func isCurrent(_ report: SubtitleReport) -> Bool {
            report.item == item && report.source == source && report.session == session && report.authorized
        }
        XCTAssertTrue(isCurrent(start))
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.status, 204)
        XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, 16, accuracy: 0.7)
        let firstPause = try await waitForReport { $0.event == "progress" && $0.paused == true && isCurrent($0) }
        let firstTicks = try XCTUnwrap(firstPause.ticks)
        XCTAssertGreaterThanOrEqual(firstTicks, 155_000_000)
        XCTAssertLessThan(firstTicks, 270_000_000)

        let menu = app.buttons["playback.externalSubtitles"].firstMatch
        func openCaptions() {
            if !menu.exists || !menu.isHittable { tapPicture(in: app) }
            XCTAssertTrue(menu.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue(menu.isHittable, app.debugDescription)
            menu.tap()
        }

        openCaptions()
        // Native iPhone Menu exposes the server's display names for inline Picker rows.
        let bitmap = app.buttons[tracks.bitmapName].firstMatch
        let offersBitmap = bitmap.waitForExistence(timeout: 6)
        attach(app.screenshot(), named: "Native caption choices on the exact MP4 edition")
        XCTAssertTrue(offersBitmap, "The playing MP4 edition should offer its exact advertised external PGS.")
        bitmap.tap()
        try await assertExternalPGSPixels(.yellow, in: app)

        openCaptions()
        let secondaryMenu = app.buttons["playback.secondarySubtitle"].firstMatch
        XCTAssertTrue(secondaryMenu.waitForExistence(timeout: 6), app.debugDescription)
        secondaryMenu.tap()
        let text = app.buttons[tracks.secondaryName].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 6), app.debugDescription)
        text.tap()
        let secondary = app.staticTexts["playback.secondarySubtitleText"]
        XCTAssertTrue(secondary.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(secondary.label, "Independent secondary cue")
        try await assertExternalPGSPixels(.yellow, in: app)
        let pausedReports = try await reports()
        XCTAssertEqual(pausedReports.filter { $0.event == "progress" }.last?.ticks, firstTicks)
        XCTAssertEqual(pausedReports.filter { $0.event == "progress" }.last?.paused, true)

        PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
        _ = try await waitForReport(after: pausedReports.count) {
            $0.event == "progress" && $0.paused == false && isCurrent($0)
        }
        try await assertExternalPGSPixels(.green, in: app, timeout: .seconds(18))
        let movingAfterCut = try await waitForReport(after: pausedReports.count) {
            $0.event == "progress" && $0.paused == false && ($0.ticks ?? 0) >= 370_000_000 && isCurrent($0)
        }
        XCTAssertEqual(movingAfterCut.method, "DirectPlay")
        XCTAssertEqual(secondary.label, "Independent secondary cue")

        PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
        XCTAssertTrue(nativePlay.isHittable, app.debugDescription)
        let secondPause = try await waitForReport(after: pausedReports.count) {
            $0.event == "progress" && $0.paused == true && isCurrent($0)
        }
        let secondTicks = try XCTUnwrap(secondPause.ticks)
        XCTAssertGreaterThanOrEqual(secondTicks, 370_000_000)
        openCaptions()
        let off = app.buttons["Off"].firstMatch
        XCTAssertTrue(off.waitForExistence(timeout: 6), app.debugDescription)
        off.tap()
        try await assertExternalPGSPixels(nil, in: app)
        XCTAssertEqual(secondary.label, "Independent secondary cue")
        let beforeClose = try await reports()
        XCTAssertEqual(beforeClose.last { $0.event == "progress" }?.ticks, secondTicks)
        XCTAssertFalse(beforeClose.contains { $0.event == "stop" })

        await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true)
        let stopped = try await waitForReport { $0.event == "stop" && $0.status == 204 && isCurrent($0) }
        XCTAssertEqual(stopped.ticks, secondTicks)
        let events = try await reports()
        XCTAssertEqual(events.filter { $0.event == "negotiate" }.count, 1)
        XCTAssertEqual(events.filter { $0.event == "edl" }.count, 1)
        XCTAssertEqual(events.filter { $0.event == "start" }.map(\.session), [session])
        XCTAssertEqual(events.filter { $0.event == "stop" }.map(\.session), [session])
        XCTAssertTrue(events.filter { ["start", "progress", "stop"].contains($0.event) }.allSatisfy(isCurrent))
        XCTAssertFalse(events.contains { $0.event == "hls" || $0.event == "encoderRelease" })
        XCTAssertTrue(events.contains { $0.event == "stream" && [200, 206].contains($0.status) })
        let reads = events.filter { $0.event == "subtitle" }
        XCTAssertEqual(reads.compactMap(\.subtitleIndex).sorted(), [tracks.bitmap, tracks.secondary].sorted())
        XCTAssertTrue(reads.allSatisfy { $0.item == item && $0.source == source && $0.authorized && $0.status == 200 })
        func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(events.allSatisfy {
            $0.authorized && normalized($0.item) == normalized(item)
                && ($0.source.map(normalized) ?? normalized(source)) == normalized(source)
        })
    }

    @MainActor
    func testStockJellyfinAlternateMovieAACDirectPlaysAndResetsForPrimary() async throws {
        try await verifyStockJellyfinAlternateMovieAAC(incompatible: false)
    }

    @MainActor
    func testStockJellyfinAlternateMovieAACRetiresIncompatibleProbe() async throws {
        try await verifyStockJellyfinAlternateMovieAAC(incompatible: true)
    }

    @MainActor
    func testStockJellyfinIPhoneAlternateAACWithOffDirectPlays() async throws {
        try await verifyStockJellyfinAlternateMovieAAC(incompatible: false, intent: .off)
    }

    @MainActor
    func testStockJellyfinIPhoneAlternateAACWithEmbeddedDirectPlays() async throws {
        try await verifyStockJellyfinAlternateMovieAAC(incompatible: false, intent: .embedded)
    }

    @MainActor
    func testStockJellyfinIPhoneAlternateAACWithSubRipDirectPlays() async throws {
        try await verifyStockJellyfinAlternateMovieAAC(incompatible: false, intent: .subrip)
    }

    @MainActor
    func testStockJellyfinIPhoneAlternateAACWithOffUsesExactFallback() async throws {
        try await verifyStockJellyfinAlternateMovieAAC(incompatible: true, intent: .off)
    }

    @MainActor
    private func verifyStockJellyfinAlternateMovieAAC(incompatible: Bool, intent: AlternateAACCaptionIntent? = nil) async throws {
        struct Stock: Decodable {
            struct Edition: Decodable {
                let edition: String
                let source: String
                let audio: Int
                let audioName: String
                let startTicks: Int64
                let embeddedIndex: Int?
                let embeddedName: String?
                let embeddedCue: String?
                let sidecarIndex: Int?
                let sidecarName: String?
                let sidecarCue: String?
                let captionDecoys: [String]?
            }
            let title: String
            let root: String
            let editions: [Edition]
        }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let viewer = env["MOONFIN_BROWSE_SEARCH_USER"],
              let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let data = env["MOONFIN_IPHONE_ALTERNATE_AAC"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the exact stock Jellyfin alternate-edition AAC fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: data)
        continueAfterFailure = false
        XCTAssertEqual(stock.editions.count, 3)
        XCTAssertEqual(stock.editions[0].source, stock.root)
        let selected = stock.editions[incompatible ? 2 : 1]
        XCTAssertNotEqual(selected.source, stock.root)

        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        if !app.navigationBars["Home"].waitForExistence(timeout: 4) {
            signInToStockJellyfin(in: app, address: address, username: viewer, password: password)
        }
        openStockResultFromSearch(stock.title, item: stock.root, in: app)

        func bottomControl(_ id: String) -> XCUIElement {
            let button = app.buttons[id].firstMatch
            for _ in 0..<5 where !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.isHittable, app.debugDescription)
            return button
        }
        func chooseEdition(_ edition: String) {
            let version = bottomControl("detail.version")
            version.tap()
            let named = app.buttons[edition].firstMatch
            XCTAssertTrue(named.waitForExistence(timeout: 8), app.debugDescription)
            named.tap()
            let changed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", edition, edition), object: version)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed)
        }
        func play(_ edition: Stock.Edition, chooseAudio: Bool, usesFallback: Bool, captionIntent: AlternateAACCaptionIntent? = nil) async throws {
            let beforePlay = try await stockSubtitleReports(address: address, key: key).count
            func reports() async throws -> [SubtitleReport] {
                Array(try await stockSubtitleReports(address: address, key: key).dropFirst(beforePlay))
            }
            func wait(_ message: String, where accepted: ([SubtitleReport]) -> Bool) async throws -> [SubtitleReport] {
                let deadline = ContinuousClock.now + .seconds(22)
                var events = try await reports()
                while !accepted(events), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(160))
                    events = try await reports()
                }
                XCTAssertTrue(accepted(events), message)
                return events
            }
            let caption: (name: String, index: Int, cue: String?)?
            switch captionIntent {
            case .off:
                caption = ("Off", -1, nil)
            case .embedded:
                caption = (try XCTUnwrap(edition.embeddedName), try XCTUnwrap(edition.embeddedIndex),
                           try XCTUnwrap(edition.embeddedCue))
            case .subrip:
                caption = (try XCTUnwrap(edition.sidecarName), try XCTUnwrap(edition.sidecarIndex),
                           try XCTUnwrap(edition.sidecarCue))
            case nil:
                caption = nil
            }
            let audio = bottomControl("detail.audio")
            let captions = app.buttons["detail.subtitles"].firstMatch
            XCTAssertEqual(audio.value as? String, "Automatic")
            XCTAssertEqual(captions.value as? String, "Automatic")
            if chooseAudio {
                audio.tap()
                let picker = app.navigationBars["Audio Track"]
                XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
                let track = app.buttons[edition.audioName].firstMatch
                for _ in 0..<4 where !track.isHittable { app.swipeUp() }
                XCTAssertTrue(track.isHittable, app.debugDescription)
                track.tap()
                XCTAssertTrue(picker.waitForNonExistence(timeout: 8))
                XCTAssertEqual(audio.value as? String, edition.audioName)
                XCTAssertEqual(captions.value as? String, "Automatic")
            }
            if let caption {
                bottomControl("detail.subtitles").tap()
                let picker = app.navigationBars["Subtitle Track"]
                XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
                let track = app.buttons[caption.name].firstMatch
                for _ in 0..<4 where !track.isHittable { app.swipeUp() }
                XCTAssertTrue(track.isHittable, app.debugDescription)
                track.tap()
                XCTAssertTrue(picker.waitForNonExistence(timeout: 8))
                XCTAssertEqual(captions.value as? String, caption.name)
                XCTAssertEqual(audio.value as? String, edition.audioName)
            }
            let play = app.buttons["detail.play"].firstMatch
            for _ in 0..<6 where !play.isHittable { app.swipeDown() }
            XCTAssertTrue(play.isHittable, app.debugDescription)
            let pending = try await reports()
            XCTAssertTrue(pending.isEmpty)
            play.tap()

            let opened = try await wait("The exact root and alternate source must start.") {
                $0.contains { $0.event == "start" && $0.item == stock.root && $0.source == edition.source }
            }
            let start = try XCTUnwrap(opened.first { $0.event == "start" })
            let session = try XCTUnwrap(start.session)
            XCTAssertEqual(start.status, 204)
            XCTAssertTrue(start.authorized)
            XCTAssertEqual(start.ticks, edition.startTicks)
            XCTAssertEqual(start.method, usesFallback ? "Transcode" : "DirectPlay")
            let approvals = opened.filter { $0.event == "editionApproval" }
            XCTAssertEqual(approvals.count, chooseAudio ? 1 : 0)
            if let proof = approvals.first {
                XCTAssertEqual(proof.status, 200)
                XCTAssertTrue(proof.authorized)
                XCTAssertEqual(proof.item, stock.root)
                XCTAssertEqual(Set(proof.editionSources ?? []), Set(stock.editions.map(\.source)))
                XCTAssertEqual(opened.first?.event, "editionApproval")
            }
            let negotiations = opened.filter { $0.event == "negotiate" }
            XCTAssertEqual(negotiations.map(\.allowsDirectPlay), usesFallback ? [true, false] : [true])
            XCTAssertEqual(negotiations.map(\.requestedAudioIndex), usesFallback ? [nil, edition.audio] : [nil])
            XCTAssertEqual(negotiations.map(\.requestedSubtitleIndex), usesFallback ? [nil, caption?.index] : [nil])
            XCTAssertTrue(negotiations.allSatisfy {
                $0.item == stock.root && $0.authorized
                    && ($0.source == edition.source || !chooseAudio && $0.source == nil)
            })
            if let caption {
                let screenshot = try await verifyAlternateAACVisibleText(
                    caption.cue, decoys: (edition.captionDecoys ?? []) + ["Automatic edition caption"]
                )
                let photo = XCTAttachment(screenshot: screenshot)
                photo.name = "Exact alternate edition \(captionIntent?.rawValue ?? "") caption intent"
                photo.lifetime = .keepAlways
                add(photo)
            }
            if usesFallback {
                let unused = try XCTUnwrap(negotiations.first?.session)
                let release = try XCTUnwrap(opened.firstIndex {
                    $0.event == "encoderRelease" && $0.session == unused && $0.status == 204 && $0.authorized
                })
                let fallback = try XCTUnwrap(opened.firstIndex { $0.event == "negotiate" && $0.allowsDirectPlay == false })
                XCTAssertLessThan(release, fallback)
                _ = try await wait("Exact alternate fallback must advance on its original clock.") {
                    $0.contains { $0.event == "progress" && $0.session == session && ($0.ticks ?? 0) > edition.startTicks }
                }
            } else {
                let selected = app.buttons["playback.audioTracks"].firstMatch
                if !selected.isHittable { tapPicture(in: app) }
                let label = chooseAudio ? "Japanese" : "English"
                let audible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS[c] %@", label),
                                                         object: selected)
                let verified = await XCTWaiter().fulfillment(of: [audible], timeout: 8)
                XCTAssertEqual(verified, .completed, app.debugDescription)
                attach(XCUIScreen.main.screenshot(), named: "Exact edition Direct Play with \(label) AAC")
            }

            await closeNativePlayer(in: app, returningTo: stock.title, checksClosePixels: true, scrollsToReturnedTitle: true)
            let ended = try await wait("Close must send one accepted Stop for the selected edition.") {
                $0.contains { $0.event == "stop" && $0.session == session && $0.status == 204 }
                    && (!usesFallback || $0.contains { $0.event == "encoderRelease" && $0.session == session && $0.status == 204 })
            }
            let stops = ended.filter { $0.event == "stop" }
            XCTAssertEqual(stops.count, 1)
            let stop = try XCTUnwrap(stops.first)
            XCTAssertEqual(stop.item, stock.root)
            XCTAssertEqual(stop.source, edition.source)
            XCTAssertTrue(stop.authorized)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(stop.ticks), edition.startTicks)
            XCTAssertEqual(ended.filter { $0.event == "edl" }.map(\.source), [edition.source])
            XCTAssertEqual(ended.filter { $0.event == "start" }.map(\.session), [session])
            XCTAssertEqual(ended.filter { $0.event == "encoderRelease" }.count, usesFallback ? 2 : 0)
            func normalized(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
            XCTAssertTrue(ended.allSatisfy { $0.authorized && normalized($0.item) == normalized(stock.root)
                && ($0.source == nil || $0.source == edition.source) })
            let reads = ended.filter { $0.event == "subtitle" }
            if !usesFallback && captionIntent == .subrip {
                XCTAssertEqual(reads.map(\.subtitleIndex), [caption?.index])
                XCTAssertTrue(reads.allSatisfy { $0.authorized && $0.item == stock.root && $0.source == edition.source && $0.status == 200 })
            } else {
                XCTAssertTrue(reads.isEmpty)
            }
            XCTAssertFalse(ended.contains { (300..<400).contains($0.status) })
            if usesFallback {
                XCTAssertFalse(ended.contains { $0.event == "stream" })
                XCTAssertTrue(ended.contains { $0.event == "hls" && $0.session == session && $0.status == 200
                    && $0.hlsAudioIndex == edition.audio
                    && (captionIntent == nil || $0.hlsSubtitleIndex == caption?.index) })
            } else {
                XCTAssertFalse(ended.contains { $0.event == "hls" })
                XCTAssertTrue(ended.contains { $0.event == "stream" && $0.session == session && $0.source == edition.source
                    && [200, 206].contains($0.status) })
            }
        }

        chooseEdition(selected.edition)
        try await play(selected, chooseAudio: true, usesFallback: incompatible, captionIntent: intent)
        if !incompatible {
            chooseEdition(stock.editions[0].edition)
            if intent == nil {
                try await play(stock.editions[0], chooseAudio: false, usesFallback: false)
            } else {
                XCTAssertEqual(app.buttons["detail.audio"].firstMatch.value as? String, "Automatic")
                XCTAssertEqual(app.buttons["detail.subtitles"].firstMatch.value as? String, "Automatic")
            }
        }
    }

    @MainActor
    func testStockJellyfinIPhoneMovieDetailsAACKeepsExactDirectPlay() async throws {
        try await verifyStockJellyfinIPhoneMovieDetailsAAC(.direct)
    }

    @MainActor
    func testStockJellyfinIPhoneMovieDetailsAACUsesExactIncompatibleFallback() async throws {
        try await verifyStockJellyfinIPhoneMovieDetailsAAC(.incompatible)
    }

    @MainActor
    func testStockJellyfinIPhoneMovieDetailsAACUsesExactAmbiguousFallback() async throws {
        try await verifyStockJellyfinIPhoneMovieDetailsAAC(.ambiguous)
    }

    @MainActor
    func testStockJellyfinIPhoneMovieDetailsAACAndOffKeepExactDirectPlay() async throws {
        try await verifyStockJellyfinIPhoneMovieDetailsAAC(.direct, subtitlesOff: true)
    }

    @MainActor
    func testStockJellyfinIPhoneMovieDetailsAACAndOffUseExactAmbiguousFallback() async throws {
        try await verifyStockJellyfinIPhoneMovieDetailsAAC(.ambiguous, subtitlesOff: true)
    }

    @MainActor
    func testStockJellyfinIPhoneMovieDetailsAACWithEmbeddedKeepsExactDirectPlay() async throws {
        try await verifyStockJellyfinIPhoneMovieDetailsAAC(.direct, captionFormat: "embedded")
    }

    @MainActor
    func testStockJellyfinIPhoneMovieDetailsAACWithSubRipKeepsExactDirectPlay() async throws {
        try await verifyStockJellyfinIPhoneMovieDetailsAAC(.direct, captionFormat: "subrip")
    }

    @MainActor
    func testStockJellyfinIPhoneMovieDetailsAACWithEmbeddedUsesExactAmbiguousFallback() async throws {
        try await verifyStockJellyfinIPhoneMovieDetailsAAC(.ambiguous, captionFormat: "embedded")
    }

    private enum MovieAACMode: Int { case direct, incompatible, ambiguous }

    @MainActor
    private func verifyStockJellyfinIPhoneMovieDetailsAAC(_ mode: MovieAACMode, subtitlesOff: Bool = false, captionFormat: String? = nil) async throws {
        struct Movie: Decodable {
            let title: String
            let item: String
            let source: String
            let track: Int
            let audioName: String
            let captionName: String?
            let captionTrack: Int?
            let cue: String?
            let decoys: [String]?
            let textFormat: String?
            let variant: String?
            let startTicks: Int64
        }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let viewer = env["MOONFIN_BROWSE_SEARCH_USER"],
              let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let data = env["MOONFIN_IPHONE_MOVIE_AAC"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the exact stock Jellyfin Movie AAC fixture.")
        }
        let movies = try JSONDecoder().decode([Movie].self, from: data)
        continueAfterFailure = false
        let movie: Movie
        if let captionFormat {
            let variant: String = switch mode {
                case .direct: "direct"
                case .ambiguous: "ambiguous"
                case .incompatible: "incompatible"
            }
            movie = try XCTUnwrap(movies.first { $0.textFormat == captionFormat && $0.variant == variant })
            XCTAssertNotNil(movie.captionTrack)
            XCTAssertNotNil(movie.cue)
        } else {
            XCTAssertEqual(movies.count, 3)
            movie = movies[mode.rawValue]
        }
        let expectedSubtitle = movie.captionName ?? (subtitlesOff ? "Off" : "Automatic")
        let subtitleIndex = subtitlesOff ? -1 : movie.captionTrack
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        if !app.navigationBars["Home"].waitForExistence(timeout: 4) {
            signInToStockJellyfin(in: app, address: address, username: viewer, password: password)
        }
        let previous = try await stockSubtitleReports(address: address, key: key).count
        func reports() async throws -> [SubtitleReport] {
            Array(try await stockSubtitleReports(address: address, key: key).dropFirst(previous))
        }
        func wait(_ description: String, matching predicate: ([SubtitleReport]) -> Bool) async throws -> [SubtitleReport] {
            let deadline = ContinuousClock.now + .seconds(22)
            var ledger = try await reports()
            while !predicate(ledger), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                ledger = try await reports()
            }
            XCTAssertTrue(predicate(ledger), description)
            return ledger
        }
        openStockResultFromSearch(movie.title, item: movie.item, in: app)
        let audio = app.buttons["detail.audio"].firstMatch
        let subtitles = app.buttons["detail.subtitles"].firstMatch
        for _ in 0..<5 where !audio.isHittable { app.swipeUp() }
        XCTAssertTrue(audio.isHittable, app.debugDescription)
        audio.tap()
        let picker = app.navigationBars["Audio Track"]
        XCTAssertTrue(picker.waitForExistence(timeout: 6))
        let row = app.buttons[movie.audioName].firstMatch
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.isHittable, app.debugDescription)
        XCTAssertTrue((row.value as? String)?.contains("AAC") == true)
        row.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 6))
        if subtitlesOff || captionFormat != nil {
            for _ in 0..<5 where !subtitles.isHittable { app.swipeUp() }
            XCTAssertTrue(subtitles.isHittable, app.debugDescription)
            subtitles.tap()
            let subtitleSheet = app.navigationBars["Subtitle Track"]
            XCTAssertTrue(subtitleSheet.waitForExistence(timeout: 6))
            let caption = app.buttons[expectedSubtitle].firstMatch
            for _ in 0..<4 where !caption.isHittable { app.swipeUp() }
            XCTAssertTrue(caption.isHittable, app.debugDescription)
            caption.tap()
            XCTAssertTrue(subtitleSheet.waitForNonExistence(timeout: 6))
        }
        XCTAssertEqual(audio.value as? String, movie.audioName)
        XCTAssertEqual(subtitles.value as? String, expectedSubtitle)
        let beforePlay = try await reports()
        XCTAssertTrue(beforePlay.isEmpty)
        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<5 where !play.isHittable { app.swipeDown() }
        XCTAssertTrue(play.isHittable, app.debugDescription)
        play.tap()

        let direct = mode == .direct
        let opened = try await wait("The selected Movie must start on its original EDL clock.") {
            $0.contains { $0.event == "start" && $0.item == movie.item && $0.source == movie.source }
        }
        let started = try XCTUnwrap(opened.first { $0.event == "start" })
        let session = try XCTUnwrap(started.session)
        XCTAssertEqual(started.status, 204)
        XCTAssertEqual(started.ticks, movie.startTicks)
        XCTAssertEqual(started.method, direct ? "DirectPlay" : "Transcode")
        let negotiations = opened.filter { $0.event == "negotiate" }
        XCTAssertEqual(negotiations.map(\.allowsDirectPlay), direct ? [true] : [true, false])
        XCTAssertEqual(negotiations.map(\.requestedAudioIndex), direct ? [nil] : [nil, movie.track])
        XCTAssertEqual(negotiations.map(\.requestedSubtitleIndex), direct ? [nil] : [nil, subtitleIndex])
        XCTAssertTrue(negotiations.allSatisfy {
            $0.item == movie.item && $0.source == movie.source && $0.authorized
        })
        if mode == .incompatible {
            let unused = try XCTUnwrap(negotiations.first?.session)
            let release = try XCTUnwrap(opened.firstIndex {
                $0.event == "encoderRelease" && $0.session == unused && $0.status == 204 && $0.authorized
            })
            let fallback = try XCTUnwrap(opened.firstIndex { $0.event == "negotiate" && $0.allowsDirectPlay == false })
            XCTAssertLessThan(release, fallback)
        } else {
            XCTAssertFalse(opened.contains { $0.event == "encoderRelease" })
        }

        if let cue = movie.cue {
            let deadline = ContinuousClock.now + .seconds(8)
            var authoredFrame: XCUIScreenshot?
            while ContinuousClock.now < deadline {
                let screenshot = XCUIScreen.main.screenshot()
                let recognition = VNRecognizeTextRequest()
                try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
                let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                if text.localizedCaseInsensitiveContains(cue) {
                    XCTAssertFalse((movie.decoys ?? []).contains { text.localizedCaseInsensitiveContains($0) })
                    authoredFrame = screenshot
                    break
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            let photo = XCTAttachment(screenshot: try XCTUnwrap(authoredFrame, "The exact authored text cue must be visible."))
            photo.name = "Exact selected AAC and \(movie.textFormat ?? "") cue on the original Movie"
            photo.lifetime = .keepAlways
            add(photo)
        }

        let anchor: SubtitleReport
        if direct {
            let selected = app.buttons["playback.audioTracks"].firstMatch
            if !selected.isHittable { tapPicture(in: app) }
            let japanese = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS[c] %@", "Japanese"), object: selected)
            let visible = await XCTWaiter().fulfillment(of: [japanese], timeout: 8)
            XCTAssertEqual(visible, .completed, app.debugDescription)
            if captionFormat == "subrip" {
                let transport = app.buttons.matching(identifier: "Play/Pause").firstMatch
                if !transport.exists || !app.showsPlaybackControl(in: transport.frame) { tapPicture(in: app) }
                XCTAssertTrue(transport.waitForExistence(timeout: 6), app.debugDescription)
                tap(transport.frame, in: app)
            } else {
                let pause = nativeTransport(in: app, paused: false).firstMatch
                let resume = nativeTransport(in: app, paused: true).firstMatch
                PlaybackChromeUITests.tapNativeTransport(pause, until: resume, in: app)
            }
            let paused = try await wait("Native Pause must report the original source.") {
                $0.contains { $0.event == "progress" && $0.session == session && $0.paused == true }
            }
            anchor = try XCTUnwrap(paused.last { $0.event == "progress" && $0.session == session && $0.paused == true })
            if subtitlesOff {
                let caption = app.buttons["playback.externalSubtitles"].firstMatch
                if !caption.isHittable { tapPicture(in: app) }
                XCTAssertTrue(caption.waitForExistence(timeout: 6), app.debugDescription)
                XCTAssertEqual(caption.value as? String, "Off")
            }
            attach(XCUIScreen.main.screenshot(), named: "Direct Play on the exact Movie with native Japanese AAC")
        } else {
            func advanced(_ event: SubtitleReport) -> Bool {
                event.event == "progress" && event.source == movie.source && event.session == session
                    && event.paused == false && (event.ticks ?? 0) > movie.startTicks
            }
            let playing = try await wait("Stock HLS must advance on the authorized original clock.") { $0.contains(where: advanced) }
            anchor = try XCTUnwrap(playing.last(where: advanced))
        }
        if subtitlesOff {
            XCTAssertLessThan(try XCTUnwrap(anchor.ticks), 350_000_000, "The forced fixture cue must still be active on the source clock.")
            let screenshot = XCUIScreen.main.screenshot()
            let recognition = VNRecognizeTextRequest()
            try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
            let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            XCTAssertFalse(text.localizedCaseInsensitiveContains("Automatic English caption"))
        }
        await closeNativePlayer(in: app, returningTo: movie.title, checksClosePixels: true, scrollsToReturnedTitle: true)
        let ended = try await wait("Close must report one accepted Stop for the exact Movie.") {
            $0.contains { $0.event == "stop" && $0.session == session && $0.status == 204 }
                && (direct || $0.contains { $0.event == "encoderRelease" && $0.session == session && $0.status == 204 })
        }
        let stops = ended.filter { $0.event == "stop" }
        XCTAssertEqual(stops.count, 1)
        let stop = try XCTUnwrap(stops.first)
        if direct { XCTAssertEqual(stop.ticks, anchor.ticks) }
        else { XCTAssertGreaterThanOrEqual(try XCTUnwrap(stop.ticks), try XCTUnwrap(anchor.ticks)) }
        XCTAssertEqual(ended.filter { $0.event == "start" }.map(\.session), [session])
        XCTAssertEqual(ended.filter { $0.event == "edl" }.map(\.source), [movie.source])
        XCTAssertFalse(ended.contains { (300..<400).contains($0.status) })
        if subtitlesOff { XCTAssertFalse(ended.contains { $0.event == "subtitle" }) }
        XCTAssertEqual(ended.filter { $0.event == "encoderRelease" }.count, mode == .incompatible ? 2 : direct ? 0 : 1)
        func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(ended.allSatisfy { $0.authorized && normalized($0.item) == normalized(movie.item)
            && ($0.source == nil || $0.source == movie.source) })
        let subtitleReads = ended.filter { $0.event == "subtitle" }
        if direct && captionFormat == "subrip" {
            XCTAssertEqual(subtitleReads.map(\.subtitleIndex), [movie.captionTrack])
            XCTAssertTrue(subtitleReads.allSatisfy { $0.authorized && $0.source == movie.source && $0.status == 200 })
        } else {
            XCTAssertTrue(subtitleReads.isEmpty)
        }
        if direct {
            XCTAssertTrue(ended.contains { $0.event == "stream" && $0.session == session && [200, 206].contains($0.status) })
            XCTAssertFalse(ended.contains { $0.event == "hls" })
        } else {
            XCTAssertFalse(ended.contains { $0.event == "stream" })
            XCTAssertTrue(ended.contains { $0.event == "hls" && $0.session == session && $0.status == 200
                && $0.hlsAudioIndex == movie.track
                && (subtitleIndex == nil || $0.hlsSubtitleIndex == subtitleIndex)
                && (captionFormat == nil || $0.hlsSubtitleMethod?.lowercased() == "encode") })
        }
    }

    @MainActor
    func testStockJellyfinIPhoneMovieEmbeddedTextKeepsExactDirectPlay() async throws {
        try await verifyStockJellyfinIPhoneMovieEmbeddedText(.direct)
    }

    @MainActor
    func testStockJellyfinIPhoneMovieEmbeddedTextUsesExactIncompatibleFallback() async throws {
        try await verifyStockJellyfinIPhoneMovieEmbeddedText(.incompatible)
    }

    @MainActor
    func testStockJellyfinIPhoneMovieEmbeddedTextUsesExactAmbiguousFallback() async throws {
        try await verifyStockJellyfinIPhoneMovieEmbeddedText(.ambiguous)
    }

    private enum MovieEmbeddedTextMode: Int { case direct, incompatible, ambiguous }

    @MainActor
    private func verifyStockJellyfinIPhoneMovieEmbeddedText(_ mode: MovieEmbeddedTextMode) async throws {
        struct Movie: Decodable {
            let title: String
            let item: String
            let source: String
            let track: Int
            let captionName: String
            let cue: String
            let decoys: [String]
            let startTicks: Int64
        }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let viewer = env["MOONFIN_BROWSE_SEARCH_USER"],
              let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let data = env["MOONFIN_IPHONE_MOVIE_EMBEDDED_TEXT"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the canonical stock Jellyfin embedded Movie text fixture.")
        }
        let movies = try JSONDecoder().decode([Movie].self, from: data)
        continueAfterFailure = false
        XCTAssertEqual(movies.count, 3)
        let movie = movies[mode.rawValue]
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        if !app.navigationBars["Home"].waitForExistence(timeout: 4) {
            signInToStockJellyfin(in: app, address: address, username: viewer, password: password)
        }
        let previous = try await stockSubtitleReports(address: address, key: key).count
        func reports() async throws -> [SubtitleReport] {
            Array(try await stockSubtitleReports(address: address, key: key).dropFirst(previous))
        }
        func wait(_ description: String, matching predicate: ([SubtitleReport]) -> Bool) async throws -> [SubtitleReport] {
            let deadline = ContinuousClock.now + .seconds(22)
            var ledger = try await reports()
            while !predicate(ledger), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                ledger = try await reports()
            }
            XCTAssertTrue(predicate(ledger), description)
            return ledger
        }
        openStockResultFromSearch(movie.title, item: movie.item, in: app)
        let subtitles = app.buttons["detail.subtitles"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        for _ in 0..<5 where !subtitles.isHittable { app.swipeUp() }
        XCTAssertTrue(subtitles.isHittable, app.debugDescription)
        subtitles.tap()
        let picker = app.navigationBars["Subtitle Track"]
        XCTAssertTrue(picker.waitForExistence(timeout: 6))
        let row = app.buttons[movie.captionName].firstMatch
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.isHittable, app.debugDescription)
        XCTAssertTrue((row.value as? String)?.contains("Internal") == true || (row.value as? String)?.contains("Embedded") == true)
        row.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 6))
        XCTAssertEqual(subtitles.value as? String, movie.captionName)
        XCTAssertEqual(audio.value as? String, "Automatic")
        let beforePlay = try await reports()
        XCTAssertTrue(beforePlay.isEmpty)
        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<5 where !play.isHittable { app.swipeDown() }
        XCTAssertTrue(play.isHittable, app.debugDescription)
        play.tap()

        let direct = mode == .direct
        let opened = try await wait("The exact Movie must start on the original EDL clock.") {
            $0.contains { $0.event == "start" && $0.item == movie.item && $0.source == movie.source }
        }
        let started = try XCTUnwrap(opened.first { $0.event == "start" })
        let session = try XCTUnwrap(started.session)
        XCTAssertEqual(started.status, 204)
        XCTAssertEqual(started.ticks, movie.startTicks)
        XCTAssertEqual(started.method, direct ? "DirectPlay" : "Transcode")
        let negotiations = opened.filter { $0.event == "negotiate" }
        XCTAssertEqual(negotiations.map(\.allowsDirectPlay), direct ? [true] : [true, false])
        XCTAssertEqual(negotiations.map(\.requestedSubtitleIndex), direct ? [nil] : [nil, movie.track])
        XCTAssertTrue(negotiations.allSatisfy {
            $0.item == movie.item && $0.source == movie.source && $0.authorized && $0.requestedAudioIndex == nil
        })
        if mode == .incompatible {
            let unused = try XCTUnwrap(negotiations.first?.session)
            let release = try XCTUnwrap(opened.firstIndex {
                $0.event == "encoderRelease" && $0.session == unused && $0.status == 204 && $0.authorized
            })
            let fallback = try XCTUnwrap(opened.firstIndex { $0.event == "negotiate" && $0.allowsDirectPlay == false })
            XCTAssertLessThan(release, fallback)
        } else {
            XCTAssertFalse(opened.contains { $0.event == "encoderRelease" })
        }
        let deadline = ContinuousClock.now + .seconds(12)
        var captured: XCUIScreenshot?
        while ContinuousClock.now < deadline {
            let screenshot = XCUIScreen.main.screenshot()
            let recognition = VNRecognizeTextRequest()
            try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
            let labels = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            if labels.localizedCaseInsensitiveContains(movie.cue) {
                XCTAssertFalse(movie.decoys.contains { labels.localizedCaseInsensitiveContains($0) })
                captured = screenshot
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        attach(try XCTUnwrap(captured, "The exact chosen French Movie caption must be visible."),
               named: "\(direct ? "Native Direct Play" : "Server Encode") exact French embedded Movie caption")
        XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)

        let anchor: SubtitleReport
        if direct {
            let pause = nativeTransport(in: app, paused: false).firstMatch
            let resume = nativeTransport(in: app, paused: true).firstMatch
            PlaybackChromeUITests.tapNativeTransport(pause, until: resume, in: app)
            let paused = try await wait("Native Pause must report the original source.") {
                $0.contains { $0.event == "progress" && $0.session == session && $0.paused == true }
            }
            anchor = try XCTUnwrap(paused.last { $0.event == "progress" && $0.session == session && $0.paused == true })
        } else {
            func advanced(_ event: SubtitleReport) -> Bool {
                event.event == "progress" && event.source == movie.source && event.session == session
                    && event.paused == false && (event.ticks ?? 0) > movie.startTicks
            }
            let playing = try await wait("Stock HLS must advance on the authorized original clock.") { $0.contains(where: advanced) }
            anchor = try XCTUnwrap(playing.last(where: advanced))
        }
        await closeNativePlayer(in: app, returningTo: movie.title, checksClosePixels: true, scrollsToReturnedTitle: true)
        let ended = try await wait("Close must report one accepted Stop for the exact Movie.") {
            $0.contains { $0.event == "stop" && $0.session == session && $0.status == 204 }
                && (direct || $0.contains { $0.event == "encoderRelease" && $0.session == session && $0.status == 204 })
        }
        let stops = ended.filter { $0.event == "stop" }
        XCTAssertEqual(stops.count, 1)
        let stop = try XCTUnwrap(stops.first)
        if direct { XCTAssertEqual(stop.ticks, anchor.ticks) }
        else { XCTAssertGreaterThanOrEqual(try XCTUnwrap(stop.ticks), try XCTUnwrap(anchor.ticks)) }
        XCTAssertEqual(ended.filter { $0.event == "start" }.map(\.session), [session])
        XCTAssertEqual(ended.filter { $0.event == "edl" }.map(\.source), [movie.source])
        XCTAssertFalse(ended.contains { $0.event == "subtitle" || (300..<400).contains($0.status) })
        XCTAssertEqual(ended.filter { $0.event == "encoderRelease" }.count, mode == .incompatible ? 2 : direct ? 0 : 1)
        func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(ended.allSatisfy { $0.authorized && normalized($0.item) == normalized(movie.item)
            && ($0.source == nil || $0.source == movie.source) })
        if direct {
            XCTAssertTrue(ended.contains { $0.event == "stream" && $0.session == session && [200, 206].contains($0.status) })
            XCTAssertFalse(ended.contains { $0.event == "hls" })
        } else {
            XCTAssertFalse(ended.contains { $0.event == "stream" })
            XCTAssertTrue(ended.contains { $0.event == "hls" && $0.session == session && $0.status == 200
                && $0.hlsSubtitleIndex == movie.track && $0.hlsSubtitleMethod?.lowercased() == "encode" })
        }
    }

    @MainActor
    func testStockJellyfinIPhoneMovieDetailsSubRipKeepsExactDirectPlay() async throws {
        try await verifyStockJellyfinIPhoneMovieDetailsSubRip(.direct)
    }

    @MainActor
    func testStockJellyfinIPhoneMovieDetailsSubRipUsesExactFallback() async throws {
        try await verifyStockJellyfinIPhoneMovieDetailsSubRip(.incompatible)
    }

    @MainActor
    func testStockJellyfinIPhoneMovieDetailsSubRipRefusesRedirect() async throws {
        try await verifyStockJellyfinIPhoneMovieDetailsSubRip(.redirect)
    }

    private enum MovieSubRipMode: Int { case direct, incompatible, redirect }

    @MainActor
    private func verifyStockJellyfinIPhoneMovieDetailsSubRip(_ mode: MovieSubRipMode) async throws {
        struct Movie: Decodable {
            let title: String
            let item: String
            let source: String
            let track: Int
            let captionName: String
            let cue: String
            let startTicks: Int64
        }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let viewer = env["MOONFIN_BROWSE_SEARCH_USER"],
              let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let data = env["MOONFIN_IPHONE_MOVIE_EXTERNAL_SUBRIP"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the canonical stock Jellyfin Movie SubRip fixture.")
        }
        let movies = try JSONDecoder().decode([Movie].self, from: data)
        continueAfterFailure = false
        XCTAssertEqual(movies.count, 3)
        let movie = movies[mode.rawValue]
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        if !app.navigationBars["Home"].waitForExistence(timeout: 4) {
            signInToStockJellyfin(in: app, address: address, username: viewer, password: password)
        }
        try await Task.sleep(for: .milliseconds(300))
        let previous = try await stockSubtitleReports(address: address, key: key).count
        func reports() async throws -> [SubtitleReport] {
            Array(try await stockSubtitleReports(address: address, key: key).dropFirst(previous))
        }
        func wait(_ description: String, matching predicate: ([SubtitleReport]) -> Bool) async throws -> [SubtitleReport] {
            let deadline = ContinuousClock.now + .seconds(22)
            var ledger = try await reports()
            while !predicate(ledger), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                ledger = try await reports()
            }
            XCTAssertTrue(predicate(ledger), description)
            return ledger
        }
        openStockResultFromSearch(movie.title, item: movie.item, in: app)
        let subtitles = app.buttons["detail.subtitles"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        for _ in 0..<5 where !subtitles.isHittable { app.swipeUp() }
        XCTAssertTrue(subtitles.isHittable, app.debugDescription)
        subtitles.tap()
        let picker = app.navigationBars["Subtitle Track"]
        XCTAssertTrue(picker.waitForExistence(timeout: 6), app.debugDescription)
        let row = app.buttons[movie.captionName].firstMatch
        for _ in 0..<3 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.isHittable, app.debugDescription)
        XCTAssertTrue((row.value as? String)?.contains("External") == true)
        row.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 6))
        XCTAssertEqual(subtitles.value as? String, movie.captionName)
        XCTAssertEqual(audio.value as? String, "Automatic")
        let beforePlay = try await reports()
        XCTAssertTrue(beforePlay.isEmpty)

        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<5 where !play.isHittable { app.swipeDown() }
        XCTAssertTrue(play.isHittable, app.debugDescription)
        play.tap()
        if mode == .redirect {
            let failure = app.alerts["Playback Unavailable"].firstMatch
            XCTAssertTrue(failure.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(failure.staticTexts["The selected subtitle is unavailable."].exists, app.debugDescription)
            XCTAssertFalse(failure.buttons["Try Server Transcoding"].exists)
            let refused = try await reports()
            XCTAssertEqual(refused.map(\.event), ["negotiate", "subtitle"])
            let read = try XCTUnwrap(refused.last)
            XCTAssertEqual(read.status, 302)
            XCTAssertEqual(read.item, movie.item)
            XCTAssertEqual(read.source, movie.source)
            XCTAssertEqual(read.subtitleIndex, movie.track)
            XCTAssertTrue(read.authorized)
            failure.buttons["Close Player"].tap()
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
            let final = try await reports()
            XCTAssertEqual(final.map(\.event), refused.map(\.event), "Refusal must send no redirected read, alternate request, or playback report.")
            return
        }

        let direct = mode == .direct
        let started = try await wait("The exact original must report its EDL opening.") {
            $0.contains { $0.event == "start" && $0.item == movie.item && $0.source == movie.source }
        }
        let start = try XCTUnwrap(started.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.status, 204)
        XCTAssertEqual(start.ticks, movie.startTicks)
        XCTAssertEqual(start.method, direct ? "DirectPlay" : "Transcode")
        let negotiations = started.filter { $0.event == "negotiate" }
        XCTAssertEqual(negotiations.map(\.allowsDirectPlay), direct ? [true] : [true, false])
        XCTAssertEqual(negotiations.map(\.requestedSubtitleIndex), direct ? [nil] : [nil, movie.track])
        XCTAssertTrue(negotiations.allSatisfy {
            $0.item == movie.item && $0.source == movie.source && $0.authorized && $0.requestedAudioIndex == nil
        })
        if direct {
            let cue = app.staticTexts["playback.subtitleText"].firstMatch
            XCTAssertTrue(cue.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(cue.label, movie.cue)
            XCTAssertFalse(app.staticTexts["playback.secondarySubtitleText"].exists)
            let read = try XCTUnwrap(started.firstIndex { $0.event == "subtitle" && $0.status == 200 })
            let report = try XCTUnwrap(started.firstIndex { $0.event == "start" })
            XCTAssertLessThan(read, report)
            XCTAssertEqual(started[read].subtitleIndex, movie.track)
            XCTAssertEqual(started[read].source, movie.source)
        } else {
            let unused = try XCTUnwrap(negotiations.first?.session)
            XCTAssertNotEqual(unused, session)
            let retired = try XCTUnwrap(started.firstIndex {
                $0.event == "encoderRelease" && $0.session == unused && $0.status == 204 && $0.authorized
            })
            let fallback = try XCTUnwrap(started.firstIndex { $0.event == "negotiate" && $0.allowsDirectPlay == false })
            XCTAssertLessThan(retired, fallback)
        }

        let closingClock: SubtitleReport
        if direct {
            let pauseControl = nativeTransport(in: app, paused: false).firstMatch
            let resumeControl = nativeTransport(in: app, paused: true).firstMatch
            PlaybackChromeUITests.tapNativeTransport(pauseControl, until: resumeControl, in: app)
            let paused = try await wait("Native Pause must report the original source.") {
                $0.contains { $0.event == "progress" && $0.session == session && $0.paused == true }
            }
            closingClock = try XCTUnwrap(paused.last { $0.event == "progress" && $0.session == session && $0.paused == true })
            let cue = app.staticTexts["playback.subtitleText"].firstMatch
            let ink = try measureIPhoneCaptionFill(cue, in: app, as: .white, background: nil)
            XCTAssertGreaterThan(ink.matching, 100, "The exact clock-aligned French cue must have visible glyphs.")
            attach(XCUIScreen.main.screenshot(), named: "Direct Play exact French external SubRip on the original EDL clock")
        } else {
            func advancesFallback(_ event: SubtitleReport) -> Bool {
                event.event == "progress" && event.source == movie.source && event.session == session
                    && event.paused == false && (event.ticks ?? 0) > movie.startTicks
            }
            let playing = try await wait("Stock HLS must advance beyond the original EDL opening.") {
                $0.contains(where: advancesFallback)
            }
            closingClock = try XCTUnwrap(playing.last(where: advancesFallback))
        }
        await closeNativePlayer(in: app, returningTo: movie.title, checksClosePixels: true, scrollsToReturnedTitle: true)
        let ended = try await wait("Close must accept one Stop for the exact approved playback.") {
            $0.contains { $0.event == "stop" && $0.session == session && $0.status == 204 }
                && (direct || $0.contains { $0.event == "encoderRelease" && $0.session == session && $0.status == 204 })
        }
        let stops = ended.filter { $0.event == "stop" }
        XCTAssertEqual(stops.count, 1)
        let stop = try XCTUnwrap(stops.first)
        if direct {
            XCTAssertEqual(stop.ticks, closingClock.ticks)
        } else {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(stop.ticks), try XCTUnwrap(closingClock.ticks))
        }
        XCTAssertEqual(ended.filter { $0.event == "start" }.map(\.session), [session])
        XCTAssertEqual(ended.filter { $0.event == "edl" }.map(\.source), [movie.source])
        XCTAssertEqual(ended.filter { $0.event == "subtitle" }.map(\.subtitleIndex), direct ? [movie.track] : [])
        XCTAssertEqual(ended.filter { $0.event == "encoderRelease" }.count, direct ? 0 : 2)
        func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(ended.allSatisfy { $0.authorized && normalized($0.item) == normalized(movie.item)
            && ($0.source == nil || $0.source == movie.source) })
        if direct {
            XCTAssertTrue(ended.contains { $0.event == "stream" && $0.session == session && [200, 206].contains($0.status) })
            XCTAssertFalse(ended.contains { $0.event == "hls" })
        } else {
            XCTAssertTrue(ended.contains { $0.event == "hls" && $0.session == session && $0.status == 200
                && $0.hlsSubtitleIndex == movie.track && $0.hlsSubtitleMethod?.lowercased() == "encode" })
        }
    }

    @MainActor
    func testStockJellyfinIPhoneMovieDetailsOffKeepsTheExactNativeSource() async throws {
        struct Movie: Decodable {
            let title: String
            let item: String
            let source: String
            let startTicks: Int64
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let user = env["MOONFIN_BROWSE_SEARCH_USER"],
              let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let data = env["MOONFIN_IPHONE_MOVIE_SUBTITLES_OFF"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the canonical stock Jellyfin Movie subtitle fixture.")
        }
        let movies = try JSONDecoder().decode([Movie].self, from: data)
        XCTAssertEqual(movies.count, 2)
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: user, password: password)

        func tapDetails(_ control: XCUIElement) {
            for _ in 0..<5 where !control.isHittable { app.swipeUp() }
            XCTAssertTrue(control.isHittable, app.debugDescription)
            control.tap()
        }

        let fallbackOnly = env["MOONFIN_IPHONE_MOVIE_SUBTITLES_OFF_FALLBACK"] == "1"
        for (index, movie) in movies.enumerated() where !fallbackOnly || index == 1 {
            let direct = index == 0
            let previous = try await stockSubtitleReports(address: address, key: key).count
            func reports() async throws -> [SubtitleReport] {
                Array(try await stockSubtitleReports(address: address, key: key).dropFirst(previous))
            }
            func wait(_ message: String, matching: ([SubtitleReport]) -> Bool) async throws -> [SubtitleReport] {
                let deadline = ContinuousClock.now + .seconds(20)
                var ledger = try await reports()
                while !matching(ledger), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(160))
                    ledger = try await reports()
                }
                XCTAssertTrue(matching(ledger), message)
                return ledger
            }

            openStockTab("Search", in: app)
            let search = app.searchFields.firstMatch
            XCTAssertTrue(search.waitForExistence(timeout: 6))
            search.tap()
            if let earlier = search.value as? String, earlier != movie.title {
                let clear = search.buttons["Clear text"].firstMatch
                if clear.exists { clear.tap() }
                else if !earlier.isEmpty, earlier != search.placeholderValue {
                    search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: earlier.count))
                }
                search.typeText(movie.title)
            }
            let keyboardSearch = app.keyboards.buttons["Search"].firstMatch
            if keyboardSearch.isHittable { keyboardSearch.tap() }
            let result = app.buttons["catalog.item.\(movie.item)"].firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
            result.tap()
            let subtitles = app.buttons["detail.subtitles"].firstMatch
            let audio = app.buttons["detail.audio"].firstMatch
            tapDetails(subtitles)
            let sheet = app.navigationBars["Subtitle Track"]
            XCTAssertTrue(sheet.waitForExistence(timeout: 6))
            let off = app.buttons["Off"].firstMatch
            XCTAssertTrue(off.waitForExistence(timeout: 6))
            off.tap()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 6))
            XCTAssertEqual(subtitles.value as? String, "Off")
            XCTAssertEqual(audio.value as? String, "Automatic")
            let beforePlay = try await reports()
            XCTAssertTrue(beforePlay.isEmpty)

            let play = app.buttons["detail.play"].firstMatch
            for _ in 0..<5 where !play.isHittable { app.swipeDown() }
            openPlayback(in: app)
            let startLedger = try await wait("The chosen canonical Movie must start on its exact original EDL clock.") {
                $0.contains { $0.event == "start" && $0.item == movie.item && $0.source == movie.source }
            }
            let start = try XCTUnwrap(startLedger.first { $0.event == "start" })
            let session = try XCTUnwrap(start.session)
            XCTAssertTrue(start.authorized)
            XCTAssertEqual(start.status, 204)
            XCTAssertEqual(start.method, direct ? "DirectPlay" : "Transcode")
            XCTAssertEqual(start.ticks, movie.startTicks)
            let negotiations = startLedger.filter { $0.event == "negotiate" }
            XCTAssertTrue(negotiations.allSatisfy {
                $0.item == movie.item && $0.source == movie.source && $0.authorized && $0.requestedAudioIndex == nil
            })
            XCTAssertEqual(negotiations.map(\.allowsDirectPlay), direct ? [true] : [true, false])
            XCTAssertEqual(negotiations.map(\.requestedSubtitleIndex), direct ? [nil] : [nil, -1])
            if !direct {
                let abandoned = try XCTUnwrap(negotiations.first?.session)
                let retired = try XCTUnwrap(startLedger.firstIndex {
                    $0.event == "encoderRelease" && $0.session == abandoned && $0.status == 204
                })
                let fallback = try XCTUnwrap(startLedger.firstIndex { $0.event == "negotiate" && $0.allowsDirectPlay == false })
                XCTAssertLessThan(retired, fallback)
            }

            let nativePause = nativeTransport(in: app, paused: false).firstMatch
            let nativePlay = nativeTransport(in: app, paused: true).firstMatch
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            let paused = try await wait("Native Pause must hold the original source.") {
                $0.contains { $0.event == "progress" && $0.session == session && $0.paused == true }
            }
            let clock = try XCTUnwrap(paused.last { $0.event == "progress" && $0.session == session && $0.paused == true }?.ticks)
            XCTAssertGreaterThanOrEqual(clock, movie.startTicks)
            if direct {
                let caption = app.buttons["playback.externalSubtitles"].firstMatch
                if !caption.isHittable { tapPicture(in: app) }
                XCTAssertTrue(caption.waitForExistence(timeout: 6), app.debugDescription)
                XCTAssertEqual(caption.value as? String, "Off")
            }

            await closeNativePlayer(in: app, returningTo: movie.title, checksClosePixels: true, scrollsToReturnedTitle: true)
            let ended = try await wait("Close must send one accepted Stop for the original Movie.") {
                $0.contains { $0.event == "stop" && $0.session == session && $0.status == 204 }
                    && (direct || $0.contains { $0.event == "encoderRelease" && $0.session == session })
            }
            XCTAssertEqual(ended.filter { $0.event == "stop" }.map(\.ticks), [clock])
            XCTAssertEqual(ended.filter { $0.event == "start" }.map(\.session), [session])
            XCTAssertEqual(ended.filter { $0.event == "edl" }.map(\.source), [movie.source])
            XCTAssertFalse(ended.contains { $0.event == "subtitle" })
            func normalizedID(_ value: String) -> String {
                value.replacingOccurrences(of: "-", with: "").lowercased()
            }
            XCTAssertTrue(ended.filter { ["start", "progress", "stop", "stream", "hls"].contains($0.event) }.allSatisfy {
                let itemMatches = $0.event == "hls" ? normalizedID($0.item) == normalizedID(movie.item) : $0.item == movie.item
                return itemMatches && $0.source == movie.source && $0.session == session && $0.authorized
            })
            if direct {
                XCTAssertTrue(ended.contains { $0.event == "stream" && [200, 206].contains($0.status) })
                XCTAssertFalse(ended.contains { $0.event == "hls" || $0.event == "encoderRelease" })
            } else {
                XCTAssertTrue(ended.contains { $0.event == "hls" && $0.session == session && $0.status == 200 })
            }
        }
    }

    // The reference track tiles hold an edition-specific choice until Play, and Cancel leaves it untouched.
    @MainActor
    func testStockJellyfinIPhoneDetailsStartsExactExternalPGSWithNativeAudioAndOff() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let supplied = fixture["MOONFIN_IPHONE_PREPLAY_PGS"], !supplied.isEmpty,
              let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"], let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let item = fixture["MOONFIN_TV_PLAYBACK_INFO_ITEM"], let source = fixture["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let edition = fixture["MOONFIN_TV_PLAYBACK_INFO_CUT"], !edition.isEmpty else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Details PGS fixture.")
        }
        struct Stock: Decodable {
            let bitmap: Int
            let bitmapName: String
            let audioName: String
            let alternateCut: String
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(supplied.utf8))
        continueAfterFailure = false

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        let title = "Playback Diagnostics Fixture"
        openStockResultFromSearch(title, item: item, in: app)

        let version = app.buttons["detail.version"].firstMatch
        let subtitles = app.buttons["detail.subtitles"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        func tapDetails(_ control: XCUIElement) {
            for _ in 0..<4 where !control.isHittable { app.swipeUp() }
            XCTAssertTrue(control.isHittable, app.debugDescription)
            control.tap()
        }
        func waitForChoice(_ value: String, on control: XCUIElement) {
            let selected = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", value, value),
                object: control)
            XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 6), .completed, app.debugDescription)
        }
        func selectEdition(_ name: String) {
            tapDetails(version)
            let choice = app.buttons[name].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
            choice.tap()
            waitForChoice(name, on: version)
        }
        func openTrackSheet(_ control: XCUIElement, title: String) -> XCUIElement {
            tapDetails(control)
            let sheet = app.navigationBars[title]
            XCTAssertTrue(sheet.waitForExistence(timeout: 6), app.debugDescription)
            return sheet
        }
        func chooseTrack(_ name: String, control: XCUIElement, sheetTitle: String) {
            let sheet = openTrackSheet(control, title: sheetTitle)
            let choice = app.buttons[name].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 6), app.debugDescription)
            choice.tap()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 6), app.debugDescription)
            waitForChoice(name, on: control)
        }
        func reports() async throws -> [SubtitleReport] {
            try await stockSubtitleReports(address: address, key: key)
        }
        func waitForReport(after count: Int = 0, file: StaticString = #filePath, line: UInt = #line,
                           matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
            let deadline = ContinuousClock.now + .seconds(15)
            repeat {
                if let event = try await reports().dropFirst(count).first(where: predicate) { return event }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as SubtitleReport?, "Stock Jellyfin did not receive the expected report.",
                                 file: file, line: line)
        }

        selectEdition(edition)
        let cancelled = openTrackSheet(subtitles, title: "Subtitle Track")
        XCTAssertTrue(app.buttons[stock.bitmapName].firstMatch.waitForExistence(timeout: 6))
        cancelled.buttons["Cancel"].tap()
        XCTAssertTrue(cancelled.waitForNonExistence(timeout: 6))
        waitForChoice("Automatic", on: subtitles)
        waitForChoice("Automatic", on: audio)
        let afterCancel = try await reports()
        XCTAssertTrue(afterCancel.isEmpty, "Cancel must not negotiate playback, fetch EDL, or read the sidecar.")

        chooseTrack(stock.bitmapName, control: subtitles, sheetTitle: "Subtitle Track")
        chooseTrack(stock.audioName, control: audio, sheetTitle: "Audio Track")
        selectEdition(stock.alternateCut)
        waitForChoice("Automatic", on: subtitles)
        selectEdition(edition)
        waitForChoice("Automatic", on: subtitles)
        waitForChoice("Automatic", on: audio)
        chooseTrack(stock.bitmapName, control: subtitles, sheetTitle: "Subtitle Track")
        let beforePlay = try await reports()
        XCTAssertTrue(beforePlay.isEmpty, "Changing editions and choosing tracks must leave playback and sidecar reads idle.")

        func playSelectedEdition(bitmap: Bool, japanese: Bool) async throws {
            let before = try await reports()
            for _ in 0..<6 where !play.isHittable { app.swipeDown() }
            openPlayback(in: app)
            let negotiation = try await waitForReport(after: before.count) { $0.event == "negotiate" }
            XCTAssertEqual(negotiation.source, source)
            XCTAssertEqual(negotiation.allowsDirectPlay, true,
                           "The exact external PGS or Off and an independently verified audio track should use the original MP4.")
            XCTAssertNil(negotiation.requestedSubtitleIndex)
            XCTAssertNil(negotiation.requestedAudioIndex)
            XCTAssertEqual(negotiation.reportedContainer?.lowercased(), "mov",
                           "Stock PlaybackInfo aliases the exact MP4 original listed in Details.")
            let nativePause = nativeTransport(in: app, paused: false).firstMatch
            let nativePlay = nativeTransport(in: app, paused: true).firstMatch
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            XCTAssertTrue(nativePlay.isHittable, app.debugDescription)
            let start = try await waitForReport(after: before.count) { $0.event == "start" }
            let session = try XCTUnwrap(start.session)
            func isCurrent(_ report: SubtitleReport) -> Bool {
                report.item == item && report.source == source && report.session == session && report.authorized
            }
            XCTAssertTrue(isCurrent(start))
            XCTAssertEqual(start.status, 204)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, 16, accuracy: 0.7)
            let paused = try await waitForReport(after: before.count) {
                $0.event == "progress" && $0.paused == true && isCurrent($0)
            }
            XCTAssertTrue((155_000_000..<270_000_000).contains(try XCTUnwrap(paused.ticks)),
                          "The paused original should be covered by the authored bitmap cue.")
            try await assertExternalPGSPixels(bitmap ? .yellow : nil, in: app)
            if japanese {
                let playerAudio = app.buttons["playback.audioTracks"].firstMatch
                if !playerAudio.exists || !playerAudio.isHittable { tapPicture(in: app) }
                XCTAssertTrue(playerAudio.waitForExistence(timeout: 6), app.debugDescription)
                XCTAssertTrue((playerAudio.value as? String)?.contains("Japanese") == true,
                              "The player must report the actual native Japanese media selection.")
            }
            await closeNativePlayer(in: app, returningTo: title, checksClosePixels: true)
            let stop = try await waitForReport(after: before.count) { $0.event == "stop" && isCurrent($0) }
            XCTAssertEqual(stop.status, 204)
            XCTAssertEqual(stop.ticks, paused.ticks)
            let ledger = try await reports()
            let played = Array(ledger.dropFirst(before.count))
            XCTAssertEqual(played.filter { $0.event == "negotiate" }.count, 1)
            XCTAssertEqual(played.filter { $0.event == "edl" }.count, 1)
            XCTAssertEqual(played.filter { $0.event == "start" }.map(\.session), [session])
            XCTAssertEqual(played.filter { $0.event == "stop" }.map(\.session), [session])
            XCTAssertTrue(played.filter { ["start", "progress", "stop"].contains($0.event) }.allSatisfy(isCurrent))
            XCTAssertTrue(played.contains { $0.event == "stream" && [200, 206].contains($0.status) })
            XCTAssertFalse(played.contains { $0.event == "hls" || $0.event == "encoderRelease" })
            let reads = played.filter { $0.event == "subtitle" }
            XCTAssertEqual(reads.compactMap(\.subtitleIndex), bitmap ? [stock.bitmap] : [])
            XCTAssertTrue(reads.allSatisfy { $0.item == item && $0.source == source && $0.status == 200 && $0.authorized })
            func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
            XCTAssertTrue(played.allSatisfy {
                $0.authorized && normalized($0.item) == normalized(item)
                    && ($0.source.map(normalized) ?? normalized(source)) == normalized(source)
            })
        }

        try await playSelectedEdition(bitmap: true, japanese: false)
        chooseTrack(stock.audioName, control: audio, sheetTitle: "Audio Track")
        waitForChoice(stock.bitmapName, on: subtitles)
        try await playSelectedEdition(bitmap: true, japanese: true)
        chooseTrack("Off", control: subtitles, sheetTitle: "Subtitle Track")
        waitForChoice(stock.audioName, on: audio)
        try await playSelectedEdition(bitmap: false, japanese: true)
    }

    // The pinned player keeps the explicit track choice across a warm manual episode change.
    @MainActor
    func testStockJellyfinIPhoneEpisodesCarriesExactExternalPGSAfterAcceptedStop() async throws {
        try await verifyStockJellyfinIPhonePGSHandoff(.episodes)
    }

    @MainActor
    func testStockJellyfinIPhoneNextUpCarriesExactExternalPGSAfterAcceptedStop() async throws {
        try await verifyStockJellyfinIPhonePGSHandoff(.nextUp)
    }

    @MainActor
    func testStockJellyfinIPhoneTimedNextUpCarriesExactExternalPGSAfterAcceptedStop() async throws {
        try await verifyStockJellyfinIPhonePGSHandoff(.autoplay)
    }

    @MainActor
    func testStockJellyfinIPhoneCreditsNextUpCarriesExactExternalPGSAfterAcceptedStop() async throws {
        try await verifyStockJellyfinIPhonePGSHandoff(.earlyNextUp)
    }

    @MainActor
    func testStockJellyfinIPhoneTimedCreditsNextUpCarriesExactExternalPGSAfterAcceptedStop() async throws {
        try await verifyStockJellyfinIPhonePGSHandoff(.earlyAutoplay)
    }

    @MainActor
    func testStockJellyfinIPhoneCreditsNextUpBackPreservesExternalPGS() async throws {
        try await verifyStockJellyfinIPhonePGSHandoff(.earlyBack)
    }

    @MainActor
    func testStockJellyfinIPhoneCreditsStillOffersSkipWithExternalPGSByDefault() async throws {
        try await verifyStockJellyfinIPhonePGSHandoff(.earlyDefault)
    }

    private enum IPhonePGSHandoffRoute {
        case episodes, nextUp, autoplay, earlyNextUp, earlyAutoplay, earlyBack, earlyDefault

        var hasEarlyCredits: Bool {
            switch self {
            case .earlyNextUp, .earlyAutoplay, .earlyBack, .earlyDefault: true
            case .episodes, .nextUp, .autoplay: false
            }
        }
    }

    @MainActor
    private func verifyStockJellyfinIPhonePGSHandoff(_ route: IPhonePGSHandoffRoute) async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_IPHONE_PGS_EPISODES_KEY"],
              let username = fixture["MOONFIN_BROWSE_SEARCH_USER"], let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let supplied = fixture["MOONFIN_IPHONE_PGS_EPISODES_STOCK"],
              let mode = fixture["MOONFIN_IPHONE_PGS_EPISODES_MODE"], ["accepted", "refused", "off", "ambiguous"].contains(mode) else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone PGS handoff fixture.")
        }
        struct Episode: Decodable {
            let id: String
            let source: String
            let start: Double
            let runtime: Int64
            let bitmap: Int
            let bitmapName: String
            let audio: Int
            let title: String
            let textName: String?
        }
        struct Stock: Decodable {
            let series: String
            let season: String
            let otherSource: String
            let first: Episode
            let second: Episode
            let creditsStart: Int64?
            let creditsEnd: Int64?
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(supplied.utf8))
        continueAfterFailure = false
        XCTAssertNotEqual(stock.first.bitmap, stock.second.bitmap)
        XCTAssertNotEqual(stock.first.audio, stock.second.audio)

        func reports(route: String = "state", method: String = "GET") async throws -> [SubtitleReport] {
            try await stockSubtitleReports(address: address, key: key, route: route, method: method)
        }
        func wait(_ context: String, after count: Int = 0, timeout: Int = 16,
                  matching predicate: (SubtitleReport) -> Bool, file: StaticString = #filePath,
                  line: UInt = #line) async throws -> SubtitleReport {
            let deadline = ContinuousClock.now + .seconds(timeout)
            repeat {
                if let found = try await reports().dropFirst(count).first(where: predicate) { return found }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as SubtitleReport?, context, file: file, line: line)
        }

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        let autoplay = route == .autoplay || route == .earlyAutoplay
        let timeoutSeconds = route == .earlyAutoplay ? 15 : autoplay ? 9 : 0
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-autoplayNextEpisode", autoplay ? "YES" : "NO",
                               "-playback.nextUpTimeout", String(timeoutSeconds * 1_000),
                               "-playback.nextUpDisplay", "extended", "-playback.mediaSegmentCountdown", "both",
                               "-siloMediaSegmentActions", "intro:askToSkip,outro:askToSkip"]
        if route != .earlyDefault {
            app.launchArguments += ["-replace_skip_outro_with_next_up", route.hasEarlyCredits ? "YES" : "NO"]
        }
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockResultFromSearch("PGS Handoff Series", item: stock.series, in: app)
        func tapCatalog(_ item: String) {
            let result = app.buttons["catalog.item." + item].firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
            result.tap()
        }
        tapCatalog(stock.season)

        func chooseDetailsSubtitle(_ name: String) {
            let button = app.buttons["detail.subtitles"].firstMatch
            for _ in 0..<5 where !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.isHittable, app.debugDescription)
            button.tap()
            let sheet = app.navigationBars["Subtitle Track"]
            XCTAssertTrue(sheet.waitForExistence(timeout: 6), app.debugDescription)
            let choice = app.buttons[name].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 6), app.debugDescription)
            choice.tap()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 6), app.debugDescription)
        }

        if mode == "ambiguous" {
            // An ambiguous bitmap must leave the target off even when the viewer saved a text choice.
            tapCatalog(stock.second.id)
            let saved = try XCTUnwrap(stock.second.textName)
            chooseDetailsSubtitle(saved)
            XCTAssertEqual(app.buttons["detail.subtitles"].firstMatch.value as? String, saved)
            let back = app.buttons["BackButton"].firstMatch
            XCTAssertTrue(back.isHittable, app.debugDescription)
            back.tap()
        }
        tapCatalog(stock.first.id)
        if mode == "ambiguous" { chooseDetailsSubtitle("Automatic") }
        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        openPlayback(in: app)
        let nativePause = nativeTransport(in: app, paused: false).firstMatch
        let nativePlay = nativeTransport(in: app, paused: true).firstMatch
        func pause() {
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            XCTAssertTrue(nativePlay.isHittable, app.debugDescription)
        }
        pause()
        let first = try await wait("The original item should start.") { $0.event == "start" && $0.item == stock.first.id }
        let firstSession = try XCTUnwrap(first.session)
        XCTAssertEqual(first.source, stock.first.source)
        XCTAssertEqual(first.method, "DirectPlay")
        XCTAssertEqual(first.ticks, Int64(stock.first.start * 10_000_000))
        let paused = try await wait("The original must pause without replacing its session.") {
            $0.event == "progress" && $0.session == firstSession && $0.paused == true
        }

        func playerControl(_ identifier: String) -> XCUIElement {
            let control = app.buttons[identifier].firstMatch
            if !control.exists || !control.isHittable { tapPicture(in: app) }
            XCTAssertTrue(control.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue(control.isHittable, app.debugDescription)
            return control
        }
        let audio = playerControl("playback.audioTracks")
        XCTAssertTrue((audio.value as? String)?.contains("English") == true, app.debugDescription)
        audio.tap()
        let japanese = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese")).firstMatch
        XCTAssertTrue(japanese.waitForExistence(timeout: 6), app.debugDescription)
        japanese.tap()
        XCTAssertTrue((playerControl("playback.audioTracks").value as? String)?.contains("Japanese") == true)

        playerControl("playback.externalSubtitles").tap()
        let pgs = app.buttons[stock.first.bitmapName].firstMatch
        XCTAssertTrue(pgs.waitForExistence(timeout: 6), app.debugDescription)
        pgs.tap()
        try await assertExternalPGSPixels(.yellow, in: app)
        _ = try await wait("The first authorized sidecar must match its exact current original.") {
            $0.event == "subtitle" && $0.item == stock.first.id && $0.source == stock.first.source
                && $0.subtitleIndex == stock.first.bitmap && $0.authorized && $0.status == 200
        }
        if mode == "off" {
            playerControl("playback.externalSubtitles").tap()
            let off = app.buttons["Off"].firstMatch
            XCTAssertTrue(off.waitForExistence(timeout: 6), app.debugDescription)
            off.tap()
            try await assertExternalPGSPixels(nil, in: app)
        }

        let next = app.buttons["playback.next-up.play"].firstMatch
        func expectSuccessorOffer() {
            XCTAssertTrue(next.waitForExistence(timeout: 8), app.debugDescription)
            let title = app.staticTexts[stock.second.title].firstMatch
            XCTAssertTrue(next.label.contains(stock.second.title) || title.exists, app.debugDescription)
        }
        func waitPastCountdown() async throws {
            let countdown = app.descendants(matching: .any)["playback.next-up.countdown"].firstMatch
            XCTAssertTrue(countdown.waitForExistence(timeout: 4), app.debugDescription)
            let remaining = try XCTUnwrap(countdown.label.split(separator: ":").last.flatMap { Int($0) })
            XCTAssertTrue((1...timeoutSeconds).contains(remaining), countdown.label)
            try await Task.sleep(for: .seconds(remaining) + .milliseconds(800))
        }

        if route == .episodes {
            playerControl("playback.episodes.open").tap()
            let firstRow = app.buttons["playback.episodes.item." + stock.first.id].firstMatch
            let second = app.buttons["playback.episodes.item." + stock.second.id].firstMatch
            XCTAssertTrue(firstRow.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(second.waitForExistence(timeout: 8), app.debugDescription)
            second.tap()
        } else {
            PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
        }
        if route.hasEarlyCredits {
            let creditsStart = try XCTUnwrap(stock.creditsStart)
            let creditsEnd = try XCTUnwrap(stock.creditsEnd)
            _ = try await wait("The exact selected edition must load its original stock Credits.") {
                $0.event == "segments" && $0.item == stock.first.id && $0.authorized && $0.status == 200
            }
            let credits = app.buttons["Skip Credits"].firstMatch
            if route == .earlyDefault {
                XCTAssertTrue(credits.waitForExistence(timeout: 12), app.debugDescription)
                XCTAssertFalse(next.exists)
            } else {
                expectSuccessorOffer()
                XCTAssertFalse(credits.exists)
            }
            let beforePromptPause = try await reports().count
            pause()
            let atCredits = try await wait("Original playback must still be paused in the playable Credits window.", after: beforePromptPause) {
                $0.event == "progress" && $0.session == firstSession && $0.source == stock.first.source && $0.paused == true
                    && ($0.ticks ?? 0) >= creditsStart && ($0.ticks ?? 0) < creditsEnd
            }
            let beforeChoice = try await reports()
            XCTAssertFalse(beforeChoice.contains { $0.event.hasPrefix("stop") || $0.event == "watched" || $0.item == stock.second.id })
            if route == .earlyBack || route == .earlyDefault {
                if route == .earlyBack {
                    let back = app.buttons["playback-close"].firstMatch
                    XCTAssertTrue(back.isHittable, app.debugDescription)
                    back.tap()
                    XCTAssertTrue(next.waitForNonExistence(timeout: 5), app.debugDescription)
                    XCTAssertFalse(credits.exists)
                    try await assertExternalPGSPixels(.yellow, in: app)
                    XCTAssertTrue((playerControl("playback.audioTracks").value as? String)?.contains("Japanese") == true)
                    let dismissed = try await reports()
                    XCTAssertFalse(dismissed.contains { $0.event.hasPrefix("stop") || $0.event == "watched" || $0.item == stock.second.id })
                    PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
                    let resumed = try await wait("Back leaves the same original moving at its existing source position.", after: dismissed.count) {
                        $0.event == "progress" && $0.session == firstSession && $0.source == stock.first.source && $0.paused == false
                    }
                    XCTAssertEqual(Double(try XCTUnwrap(resumed.ticks)), Double(try XCTUnwrap(atCredits.ticks)), accuracy: 2_500_000)
                    XCTAssertFalse(next.exists)
                    pause()
                } else {
                    try await assertExternalPGSPixels(.yellow, in: app)
                }
                await closeNativePlayer(in: app, returningTo: stock.first.title, checksClosePixels: true)
                let stopped = try await wait("Native Close after browsing Credits must stop the exact original once.") {
                    $0.event == "stop" && $0.session == firstSession && $0.source == stock.first.source && $0.status == 204
                }
                XCTAssertLessThan(try XCTUnwrap(stopped.ticks), creditsEnd)
                let final = try await reports()
                XCTAssertEqual(final.filter { $0.event == "stop" }.map(\.session), [firstSession])
                XCTAssertEqual(final.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex), [stock.first.bitmap])
                XCTAssertFalse(final.contains { $0.event == "watched" || $0.item == stock.second.id || $0.source == stock.otherSource })
                return
            }
            if autoplay { try await waitPastCountdown() }
            else { next.tap() }
        }
        let heldStop = try await wait("The handoff must first request a Stop for the exact authorized original.",
                                     timeout: route == .episodes ? 16 : 32) {
            $0.event == "stopPending" && $0.item == stock.first.id && $0.source == stock.first.source && $0.session == firstSession
        }
        XCTAssertTrue(heldStop.authorized)
        XCTAssertEqual(heldStop.ticks, route == .episodes ? paused.ticks : stock.first.runtime)
        if route != .episodes && !route.hasEarlyCredits {
            expectSuccessorOffer()
            if autoplay { try await waitPastCountdown() }
            else {
                XCTAssertFalse(app.descendants(matching: .any)["playback.next-up.countdown"].firstMatch.exists)
                next.tap()
            }
        }
        if route != .episodes { try await Task.sleep(for: .milliseconds(400)) }
        let held = try await reports()
        XCTAssertFalse(held.contains { $0.item == stock.second.id || $0.source == stock.otherSource || $0.event == "watched" })
        if route != .episodes {
            XCTAssertFalse(held.contains { $0.event == "stop" })
            _ = try await reports(route: "release", method: "POST")
        }
        if mode == "refused" {
            let refusalStatus = route.hasEarlyCredits ? 401 : 409
            let refused = try await wait("Jellyfin refused that exact old Stop.") {
                $0.event == "stop" && $0.session == firstSession && $0.status == refusalStatus
            }
            XCTAssertEqual(refused.source, stock.first.source)
            let alert = app.alerts["Playback Unavailable"].firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            if route != .episodes {
                let close = alert.buttons["Close Player"]
                XCTAssertTrue(close.exists, app.debugDescription)
                close.tap()
                XCTAssertTrue(app.buttons["detail.play"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
                let final = try await reports()
                XCTAssertEqual(final.filter { $0.event == "start" }.map(\.session), [firstSession])
                XCTAssertEqual(final.filter { $0.event == "stop" && $0.session == firstSession }.map(\.status), [refusalStatus])
                XCTAssertFalse(final.contains { $0.item == stock.second.id || $0.source == stock.otherSource || $0.event == "watched" })
                return
            }
            alert.buttons["OK"].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 6), app.debugDescription)
            try await assertExternalPGSPixels(.yellow, in: app)
            let beforeResume = try await reports()
            PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
            _ = try await wait("The same original must remain controllable after refusal.", after: beforeResume.count) {
                $0.event == "progress" && $0.item == stock.first.id && $0.source == stock.first.source
                    && $0.session == firstSession && $0.paused == false && ($0.ticks ?? 0) >= (paused.ticks ?? 0)
            }
            pause()
            let beforeClose = try await reports().count
            await closeNativePlayer(in: app, returningTo: stock.first.title, checksClosePixels: true)
            _ = try await wait("Native Close should stop the still-active original.", after: beforeClose) {
                $0.event == "stop" && $0.session == firstSession && $0.source == stock.first.source && $0.status == 204
            }
            let final = try await reports()
            XCTAssertEqual(final.filter { $0.event == "start" }.map(\.session), [firstSession])
            XCTAssertEqual(final.filter { $0.event == "stop" && $0.session == firstSession }.map(\.status), [409, 204])
            XCTAssertFalse(final.contains { $0.item == stock.second.id || $0.source == stock.otherSource })
            return
        }

        if route == .episodes { _ = try await reports(route: "release", method: "POST") }
        _ = try await wait("The old Stop must succeed before the successor opens.") {
            $0.event == "stop" && $0.session == firstSession && $0.status == 204
        }
        let successor = try await wait("The authorized successor must stay on its original Direct Play source.") {
            $0.event == "start" && $0.item == stock.second.id
        }
        let nextSession = try XCTUnwrap(successor.session)
        XCTAssertNotEqual(nextSession, firstSession)
        XCTAssertEqual(successor.source, stock.second.source)
        XCTAssertEqual(successor.method, "DirectPlay")
        XCTAssertEqual(successor.ticks, Int64(stock.second.start * 10_000_000))
        pause()
        _ = try await wait("Pause the exact successor on its original source clock.") {
            $0.event == "progress" && $0.session == nextSession && $0.paused == true
        }
        try await assertExternalPGSPixels(mode == "accepted" ? .green : nil, in: app)
        XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists,
                       "The same-language text decoy cannot replace a bitmap or the explicit Off choice.")
        XCTAssertTrue((playerControl("playback.audioTracks").value as? String)?.contains("Japanese") == true,
                      "The independently verified native Japanese selection must survive its changed source index.")
        await closeNativePlayer(in: app, returningTo: stock.first.title, checksClosePixels: true)
        _ = try await wait("Native Close must retire the exact successor.") {
            $0.event == "stop" && $0.session == nextSession && $0.status == 204
        }
        let final = try await reports()
        let oldStopIndex = try XCTUnwrap(final.firstIndex { $0.event == "stop" && $0.session == firstSession })
        let nextEventIndex = try XCTUnwrap(final.firstIndex { $0.item == stock.second.id })
        XCTAssertLessThan(oldStopIndex, nextEventIndex)
        XCTAssertEqual(final.filter { $0.event == "stop" }.map(\.session), [firstSession, nextSession])
        let reads = final.filter { $0.event == "subtitle" }
        XCTAssertEqual(reads.compactMap(\.subtitleIndex), mode == "accepted" ? [stock.first.bitmap, stock.second.bitmap] : [stock.first.bitmap])
        XCTAssertTrue(reads.allSatisfy { event in
            let expected = event.item == stock.first.id ? stock.first : stock.second
            return event.item == expected.id && event.source == expected.source && event.status == 200 && event.authorized
        })
        XCTAssertFalse(final.contains { $0.source == stock.otherSource || $0.event == "hls" || $0.event == "watched" })
        XCTAssertTrue(final.allSatisfy(\.authorized))

        if mode == "accepted" || mode == "ambiguous" {
            let back = app.buttons["BackButton"].firstMatch
            XCTAssertTrue(back.isHittable, app.debugDescription)
            back.tap()
            tapCatalog(stock.second.id)
            let subtitles = app.buttons["detail.subtitles"].firstMatch
            XCTAssertTrue(subtitles.waitForExistence(timeout: 6), app.debugDescription)
            let expected = mode == "ambiguous" ? try XCTUnwrap(stock.second.textName) : "Automatic"
            XCTAssertEqual(subtitles.value as? String, expected,
                           "A bitmap handoff must leave fresh Details preferences intact.")
        }
    }

    // The pinned track picker exposes the current edition's bitmap and an explicit Off choice.
    @MainActor
    func testStockJellyfinIPhoneSelectsEmbeddedPGSOnItsActiveSource() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let username = environment["MOONFIN_BROWSE_SEARCH_USER"], let password = environment["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let key = environment["MOONFIN_IPHONE_EMBEDDED_PGS_KEY"], let encoded = environment["MOONFIN_IPHONE_EMBEDDED_PGS_STOCK"],
              let expectedStatus = environment["MOONFIN_IPHONE_EMBEDDED_PGS_STATUS"].flatMap(Int.init) else {
            throw XCTSkip("Run the disposable stock Jellyfin embedded PGS fixture for iPhone.")
        }
        struct Stock: Decodable {
            let item: String
            let source: String
            let alternate: String
            let title: String
            let cut: String
            let bitmap: Int
            let bitmapName: String
            let decoyName: String
            let audio: Int
            let audioName: String
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        func reports() async throws -> [SubtitleReport] {
            try await stockSubtitleReports(address: address, key: key)
        }
        func wait(_ message: String, after count: Int = 0, matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
            let deadline = ContinuousClock.now + .seconds(25)
            repeat {
                if let event = try await reports().dropFirst(count).first(where: predicate) { return event }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as SubtitleReport?, message)
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockResultFromSearch(stock.title, item: stock.item, in: app)
        func chooseDetails(_ identifier: String, _ title: String) {
            let target = app.buttons[identifier].firstMatch
            for _ in 0..<5 where !target.isHittable { app.swipeUp() }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
            let choice = app.buttons[title].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
            choice.tap()
            let applied = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", title, title), object: target)
            XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 6), .completed, app.debugDescription)
        }
        chooseDetails("detail.version", stock.cut)
        chooseDetails("detail.audio", stock.audioName)
        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        openPlayback(in: app)
        let nativePause = nativeTransport(in: app, paused: false).firstMatch
        let nativePlay = nativeTransport(in: app, paused: true).firstMatch
        let start = try await wait("The selected exact MKV and audio must start at original EDL second eight.") {
            $0.event == "start" && $0.item == stock.item && $0.source == stock.source && $0.ticks == 80_000_000
        }
        XCTAssertEqual(start.method, "Transcode")
        let firstSession = try XCTUnwrap(start.session)
        let beforePause = try await reports()
        XCTAssertEqual(beforePause.filter { $0.event == "negotiate" }.map(\.requestedAudioIndex), [stock.audio])
        PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
        let paused = try await wait("Pause before the second EDL cut.", after: beforePause.count) {
            $0.event == "progress" && $0.session == firstSession && $0.paused == true
        }
        XCTAssertTrue((80_000_000..<180_000_000).contains(try XCTUnwrap(paused.ticks)))
        try await assertExternalPGSPixels(nil, in: app)

        let menu = app.buttons["playback.externalSubtitles"].firstMatch
        func chooseCaption(_ name: String) {
            if !menu.isHittable { tapPicture(in: app) }
            XCTAssertTrue(menu.isHittable, app.debugDescription)
            menu.tap()
            let candidate = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            XCTAssertTrue(candidate.waitForExistence(timeout: 6), app.debugDescription)
            if name == stock.bitmapName {
                XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).count, 1,
                               "The verified bitmap should have one in-player choice.")
                XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", stock.decoyName)).firstMatch.exists)
            }
            candidate.tap()
        }
        let beforeSelection = try await reports()
        XCTAssertFalse(beforeSelection.contains { $0.event == "subtitle" || $0.source == stock.alternate })
        chooseCaption(stock.bitmapName)
        let delivery = try await wait("The native picker should request the active edition's SUP.", after: beforeSelection.count) {
            ($0.event == "subtitle" && $0.item == stock.item && $0.source == stock.source && $0.subtitleIndex == stock.bitmap)
                || ($0.event == "negotiate" && $0.requestedSubtitleIndex == stock.bitmap)
        }
        XCTAssertTrue(delivery.authorized)
        var activeSession = firstSession
        if expectedStatus == 403 {
            XCTAssertEqual(delivery.event, "subtitle")
            XCTAssertEqual(delivery.status, 403)
            let alert = app.alerts["Subtitles Unavailable"].firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 6), app.debugDescription)
            alert.buttons["OK"].tap()
            try await assertExternalPGSPixels(nil, in: app)
        } else if delivery.event == "negotiate" || expectedStatus == 404 {
            let replacement = try await wait("The legacy fallback renders the exact bitmap in Jellyfin's replacement video.", after: beforeSelection.count) {
                $0.event == "start" && $0.item == stock.item && $0.source == stock.source && $0.session != firstSession
            }
            activeSession = try XCTUnwrap(replacement.session)
            XCTAssertEqual(Double(try XCTUnwrap(replacement.ticks)), Double(try XCTUnwrap(paused.ticks)), accuracy: 2_000_000)
            try await assertExternalPGSPixels(.yellow, in: app, appRendered: false, timeout: .seconds(12))
            XCTAssertEqual(delivery.event, "subtitle", "The exact embedded bitmap should try same-stream extraction before replacing playback.")
            XCTAssertEqual(delivery.status, 404)
        } else {
            XCTAssertEqual(delivery.status, 200)
            try await assertExternalPGSPixels(.yellow, in: app)
        }

        let selected = try await reports()
        if expectedStatus != 404 {
            XCTAssertEqual(selected.filter { $0.event == "negotiate" }.count, 1)
            XCTAssertEqual(selected.last { $0.event == "progress" && $0.session == firstSession }?.ticks, paused.ticks)
            XCTAssertFalse(selected.contains { $0.event == "stop" || $0.event == "encoderRelease" })
            PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
            _ = try await wait("The same native item should move to the second original cue across the EDL cut.", after: selected.count) {
                $0.event == "progress" && $0.session == firstSession && $0.paused == false && ($0.ticks ?? 0) >= 260_000_000
            }
            if expectedStatus == 200 { try await assertExternalPGSPixels(.green, in: app) }
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            _ = try await wait("Pause the same exact source on its second cue before Off.", after: selected.count) {
                $0.event == "progress" && $0.session == firstSession && $0.paused == true && ($0.ticks ?? 0) >= 260_000_000
            }
        }
        let beforeOff = try await reports()
        let currentPause = beforeOff.last { $0.event == "progress" && $0.session == activeSession && $0.paused == true }
        let finalPause = try XCTUnwrap(currentPause?.ticks ?? (expectedStatus == 404 ? paused.ticks : nil))
        chooseCaption("Off")
        if expectedStatus == 404 {
            let restarted = try await wait("After the exceptional burn fallback, Off should restore the exact clean paused video.", after: beforeOff.count) {
                $0.event == "start" && $0.item == stock.item && $0.source == stock.source && $0.session != activeSession
            }
            activeSession = try XCTUnwrap(restarted.session)
            XCTAssertEqual(Double(try XCTUnwrap(restarted.ticks)), Double(finalPause), accuracy: 2_000_000)
        }
        try await assertExternalPGSPixels(nil, in: app, timeout: .seconds(12))
        let cleared = try await reports()
        if expectedStatus != 404 {
            XCTAssertEqual(cleared.last { $0.event == "progress" && $0.session == firstSession }?.ticks, finalPause)
            XCTAssertFalse(cleared.contains { $0.event == "stop" || $0.event == "encoderRelease" })
        }
        await closeNativePlayer(in: app, returningTo: stock.title, checksClosePixels: true)
        let stopped = try await wait("Only the real native Close can end the active exact stream.", after: cleared.count) {
            $0.event == "stop" && $0.session == activeSession && $0.source == stock.source && $0.status == 204
        }
        XCTAssertEqual(Double(try XCTUnwrap(stopped.ticks)), Double(finalPause), accuracy: 2_000_000)
        _ = try await wait("Close should release the same active encoder.", after: cleared.count) {
            $0.event == "encoderRelease" && $0.session == activeSession && $0.status == 204
        }
        let final = try await reports()
        let planCount = expectedStatus == 404 ? 3 : 1
        XCTAssertEqual(final.filter { $0.event == "negotiate" }.map(\.requestedAudioIndex), Array(repeating: stock.audio, count: planCount))
        let started = final.filter { $0.event == "start" }.map(\.session)
        XCTAssertEqual(Set(started).count, planCount)
        XCTAssertEqual(final.filter { $0.event == "stop" }.map(\.session), started)
        XCTAssertEqual(final.filter { $0.event == "encoderRelease" }.map(\.session), started)
        let reads = final.filter { $0.event == "subtitle" }
        XCTAssertEqual(reads.map(\.subtitleIndex), [stock.bitmap])
        XCTAssertEqual(reads.map(\.status), [expectedStatus])
        XCTAssertTrue(reads.allSatisfy { $0.item == stock.item && $0.source == stock.source })
        XCTAssertFalse(final.contains { $0.source == stock.alternate || !$0.authorized })
    }

    // Translates Nouveau's explicit source, audio and subtitle choices to the signed iPhone Details flow.
    @MainActor
    func testStockJellyfinIPhoneDetailsStartsExactEmbeddedPGSAndAudio() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let username = environment["MOONFIN_BROWSE_SEARCH_USER"], let password = environment["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let key = environment["MOONFIN_IPHONE_EMBEDDED_PGS_KEY"], let encoded = environment["MOONFIN_IPHONE_EMBEDDED_PGS_STOCK"],
              let extractionStatus = environment["MOONFIN_IPHONE_EMBEDDED_PGS_STATUS"].flatMap(Int.init),
              let cleanupStatus = environment["MOONFIN_IPHONE_EMBEDDED_PGS_RELEASE_STATUS"].flatMap(Int.init) else {
            throw XCTSkip("Run the disposable stock iPhone embedded PGS fixture with --entry details.")
        }
        struct Stock: Decodable {
            let item: String
            let source: String
            let alternate: String
            let title: String
            let cut: String
            let alternateCut: String
            let bitmap: Int
            let bitmapName: String
            let decoyName: String
            let audio: Int
            let audioName: String
            let defaultAudio: Int
        }
        struct CaptionRoute: Decodable {
            let source: String?
            let session: String?
            let audio: String?
            let subtitle: String?
            let method: String?
        }
        struct Receipt: Decodable {
            let events: [SubtitleReport]
            let captionRoutes: [CaptionRoute]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func wait(_ message: String, after count: Int = 0, matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
            let deadline = ContinuousClock.now + .seconds(25)
            repeat {
                if let match = try await receipt().events.dropFirst(count).first(where: predicate) { return match }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as SubtitleReport?, message)
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockResultFromSearch(stock.title, item: stock.item, in: app)
        let version = app.buttons["detail.version"].firstMatch
        let captions = app.buttons["detail.subtitles"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        func tapDetails(_ target: XCUIElement) {
            for _ in 0..<5 where !target.isHittable { app.swipeUp() }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }
        func expectChoice(_ name: String, on target: XCUIElement) {
            let applied = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", name, name), object: target)
            XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 6), .completed, app.debugDescription)
        }
        func chooseEdition(_ name: String) {
            tapDetails(version)
            let choice = app.buttons[name].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
            choice.tap()
            expectChoice(name, on: version)
        }
        func openTrackSheet(_ target: XCUIElement, title: String) -> XCUIElement {
            tapDetails(target)
            let sheet = app.navigationBars[title]
            XCTAssertTrue(sheet.waitForExistence(timeout: 6), app.debugDescription)
            return sheet
        }
        func choose(_ title: String, on target: XCUIElement, sheetTitle: String) {
            let sheet = openTrackSheet(target, title: sheetTitle)
            let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 6), app.debugDescription)
            choice.tap()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 6), app.debugDescription)
            expectChoice(title, on: target)
        }
        func verifyExactSelectedRequests(_ events: [SubtitleReport]) {
            XCTAssertFalse(events.contains { $0.source == stock.alternate || !$0.authorized })
            XCTAssertTrue(events.filter { $0.event == "subtitle" }.allSatisfy {
                $0.item == stock.item && $0.source == stock.source && $0.subtitleIndex == stock.bitmap
            })
        }

        chooseEdition(stock.alternateCut)
        chooseEdition(stock.cut)
        expectChoice("Automatic", on: audio)
        let cancelled = openTrackSheet(captions, title: "Subtitle Track")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", stock.bitmapName)).firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", stock.decoyName)).firstMatch.exists)
        cancelled.buttons["Cancel"].tap()
        XCTAssertTrue(cancelled.waitForNonExistence(timeout: 6))
        expectChoice("Automatic", on: captions)
        let idle = try await receipt()
        XCTAssertTrue(idle.events.isEmpty)
        XCTAssertTrue(idle.captionRoutes.isEmpty)
        let nativePause = nativeTransport(in: app, paused: false).firstMatch
        let nativePlay = nativeTransport(in: app, paused: true).firstMatch

        func playChoice(bitmap: Bool, japanese: Bool, crossesEdit: Bool = false) async throws {
            if japanese { choose(stock.audioName, on: audio, sheetTitle: "Audio Track") }
            choose(bitmap ? stock.bitmapName : "Off", on: captions, sheetTitle: "Subtitle Track")
            let before = try await receipt()
            for _ in 0..<6 where !play.isHittable { app.swipeDown() }
            XCTAssertTrue(play.isHittable, app.debugDescription)
            play.tap()

            if extractionStatus == 403 || cleanupStatus == 409 {
                let alert = app.alerts["Playback Unavailable"].firstMatch
                XCTAssertTrue(alert.waitForExistence(timeout: 10), app.debugDescription)
                let failed = try await receipt()
                let newEvents = Array(failed.events.dropFirst(before.events.count))
                let plans = newEvents.filter { $0.event == "negotiate" }
                let releases = newEvents.filter { $0.event == "encoderRelease" }
                XCTAssertEqual(plans.map(\.requestedSubtitleIndex), [-1])
                XCTAssertEqual(newEvents.filter { $0.event == "subtitle" }.map(\.status), [extractionStatus])
                XCTAssertEqual(releases.map(\.status), [cleanupStatus])
                XCTAssertNotNil(plans.first?.session)
                XCTAssertEqual(releases.map(\.session), plans.map(\.session))
                XCTAssertFalse(newEvents.contains { ["hls", "start", "stop"].contains($0.event) })
                verifyExactSelectedRequests(newEvents)
                alert.buttons["Close Player"].tap()
                XCTAssertTrue(play.waitForExistence(timeout: 8))
                return
            }

            let opened = try await wait("The exact selected MKV should begin on its original EDL source clock.", after: before.events.count) {
                $0.event == "start" && $0.item == stock.item && $0.source == stock.source
            }
            let session = try XCTUnwrap(opened.session)
            XCTAssertEqual(opened.method, "Transcode")
            XCTAssertEqual(opened.ticks, 80_000_000)
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            let paused = try await wait("Pause at a playable original position before the second cut.", after: before.events.count) {
                $0.event == "progress" && $0.session == session && $0.paused == true
            }
            XCTAssertTrue((80_000_000..<180_000_000).contains(try XCTUnwrap(paused.ticks)))
            let active = try await receipt()
            let route = try XCTUnwrap(active.captionRoutes.first { $0.session == session })
            XCTAssertEqual(route.source, stock.source)
            if japanese { XCTAssertEqual(route.audio, String(stock.audio)) }
            else { XCTAssertTrue(route.audio == nil || route.audio == String(stock.defaultAudio)) }
            let burned = route.method?.lowercased() == "encode"
            try await assertExternalPGSPixels(bitmap ? .yellow : nil, in: app, appRendered: !burned)
            let events = Array(active.events.dropFirst(before.events.count))
            let fallback = bitmap && extractionStatus == 404
            let plans = events.filter { $0.event == "negotiate" }
            XCTAssertEqual(plans.map(\.requestedSubtitleIndex), fallback ? [-1, stock.bitmap] : [-1],
                           "Native embedded startup should negotiate one caption-free plan.")
            let reads = events.filter { $0.event == "subtitle" }
            XCTAssertEqual(reads.map(\.subtitleIndex), bitmap ? [stock.bitmap] : [])
            XCTAssertEqual(reads.map(\.status), bitmap ? [extractionStatus] : [])
            XCTAssertTrue(plans.allSatisfy { $0.source == stock.source && $0.requestedAudioIndex == (japanese ? stock.audio : nil) })
            XCTAssertEqual(burned, fallback)
            if fallback {
                let release = try XCTUnwrap(events.firstIndex { $0.event == "encoderRelease" })
                let replacement = try XCTUnwrap(events.lastIndex { $0.event == "negotiate" })
                XCTAssertLessThan(release, replacement)
                XCTAssertEqual(events[release].status, 204)
                XCTAssertEqual(events[release].session, plans.first?.session)
                XCTAssertNotNil(plans.first?.session)
                XCTAssertNotEqual(events[release].session, session)
                XCTAssertEqual(route.subtitle, String(stock.bitmap))
            } else {
                XCTAssertEqual(route.subtitle, "-1")
                XCTAssertFalse(events.contains { $0.event == "stop" || $0.event == "encoderRelease" })
            }
            if crossesEdit {
                PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
                _ = try await wait("Playback should cross the original EDL cut in the same session.", after: active.events.count) {
                    $0.event == "progress" && $0.session == session && $0.paused == false && ($0.ticks ?? 0) >= 260_000_000
                }
                try await assertExternalPGSPixels(.green, in: app)
                PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            }
            await closeNativePlayer(in: app, returningTo: stock.title, checksClosePixels: true)
            _ = try await wait("Native Close should get one accepted Stop for the exact started plan.", after: active.events.count) {
                $0.event == "stop" && $0.session == session && $0.source == stock.source && $0.status == 204
            }
            _ = try await wait("Native Close should release the same encoder.", after: active.events.count) {
                $0.event == "encoderRelease" && $0.session == session && $0.status == 204
            }
            let final = try await receipt().events.dropFirst(before.events.count)
            XCTAssertEqual(final.filter { $0.event == "start" }.map(\.session), [session])
            XCTAssertEqual(final.filter { $0.event == "stop" }.map(\.session), [session])
            verifyExactSelectedRequests(Array(final))
        }

        if extractionStatus == 200 {
            try await playChoice(bitmap: true, japanese: false)
            try await playChoice(bitmap: true, japanese: true, crossesEdit: true)
            chooseEdition(stock.alternateCut)
            chooseEdition(stock.cut)
            try await playChoice(bitmap: false, japanese: true)
        } else {
            try await playChoice(bitmap: true, japanese: true)
        }
    }

    // The reference episode picker carries the chosen full track rather than a same-language forced track.
    @MainActor
    func testStockJellyfinIPhoneEpisodesCarriesExactEmbeddedPGSAfterAcceptedStop() async throws {
        try await verifyStockJellyfinIPhoneEmbeddedPGSHandoff(.episodes)
    }

    @MainActor
    func testStockJellyfinIPhoneTerminalNextUpCarriesExactEmbeddedPGS() async throws {
        try await verifyStockJellyfinIPhoneEmbeddedPGSHandoff(.nextUp)
    }

    @MainActor
    func testStockJellyfinIPhoneTerminalAutoplayCarriesExactEmbeddedPGS() async throws {
        try await verifyStockJellyfinIPhoneEmbeddedPGSHandoff(.autoplay)
    }

    @MainActor
    func testStockJellyfinIPhoneCreditsNextUpCarriesExactEmbeddedPGS() async throws {
        try await verifyStockJellyfinIPhoneEmbeddedPGSHandoff(.earlyNextUp)
    }

    @MainActor
    func testStockJellyfinIPhoneTimedCreditsNextUpCarriesExactEmbeddedPGS() async throws {
        try await verifyStockJellyfinIPhoneEmbeddedPGSHandoff(.earlyAutoplay)
    }

    @MainActor
    func testStockJellyfinIPhoneCreditsNextUpBackKeepsEmbeddedPGS() async throws {
        try await verifyStockJellyfinIPhoneEmbeddedPGSHandoff(.earlyBack)
    }

    @MainActor
    func testStockJellyfinIPhoneCreditsStillOffersSkipWithEmbeddedPGS() async throws {
        try await verifyStockJellyfinIPhoneEmbeddedPGSHandoff(.earlyDefault)
    }

    private enum IPhoneEmbeddedPGSHandoff {
        case episodes, nextUp, autoplay, earlyNextUp, earlyAutoplay, earlyBack, earlyDefault

        var usesEarlyCredits: Bool {
            switch self {
            case .earlyNextUp, .earlyAutoplay, .earlyBack, .earlyDefault: true
            case .episodes, .nextUp, .autoplay: false
            }
        }
    }

    @MainActor
    private func verifyStockJellyfinIPhoneEmbeddedPGSHandoff(_ route: IPhoneEmbeddedPGSHandoff) async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_IPHONE_PGS_EPISODES_KEY"],
              let username = fixture["MOONFIN_BROWSE_SEARCH_USER"], let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let encoded = fixture["MOONFIN_IPHONE_PGS_EPISODES_STOCK"], let mode = fixture["MOONFIN_IPHONE_PGS_EPISODES_MODE"],
              ["accepted", "refused", "release-refused", "off", "ambiguous", "forced-only", "unavailable"].contains(mode) else {
            throw XCTSkip("Run the disposable stock Jellyfin embedded iPhone episode handoff fixture.")
        }
        struct Episode: Decodable {
            let id: String
            let source: String
            let start: Double
            let runtime: Int64
            let bitmap: Int
            let bitmapTitle: String
            let audio: Int
            let audioName: String
            let title: String
            let textName: String?
        }
        struct Stock: Decodable {
            let series: String
            let season: String
            let otherSource: String
            let first: Episode
            let second: Episode
            let creditsStart: Int64?
            let creditsEnd: Int64?
        }
        struct CaptionRoute: Decodable {
            let source: String?
            let session: String?
            let audio: String?
            let subtitle: String?
            let method: String?
        }
        struct Receipt: Decodable {
            let events: [SubtitleReport]
            let captionRoutes: [CaptionRoute]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        XCTAssertNotEqual(stock.first.bitmap, stock.second.bitmap)
        XCTAssertNotEqual(stock.first.audio, stock.second.audio)
        func receipt(_ route: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func wait(_ message: String, after count: Int = 0, timeout: Duration = .seconds(19),
                  matching predicate: (SubtitleReport) -> Bool) async throws -> SubtitleReport {
            let deadline = ContinuousClock.now + timeout
            repeat {
                if let found = try await receipt().events.dropFirst(count).first(where: predicate) { return found }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as SubtitleReport?, message)
        }
        func assertCleanRendition(_ start: SubtitleReport, audio: Int, in receipt: Receipt) throws {
            let rendition = try XCTUnwrap(receipt.captionRoutes.first { $0.session == start.session })
            XCTAssertEqual(rendition.source, start.source)
            XCTAssertEqual(rendition.audio, String(audio))
            XCTAssertTrue(rendition.subtitle == nil || rendition.subtitle == "-1")
            XCTAssertNotEqual(rendition.method?.lowercased(), "encode")
        }
        func expectOnlyOriginal(_ events: [SubtitleReport]) {
            XCTAssertFalse(events.contains { $0.item == stock.second.id || $0.source == stock.otherSource })
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        let autoplay = route == .autoplay || route == .earlyAutoplay
        let timeoutSeconds = route == .earlyAutoplay ? 15 : autoplay ? 9 : 0
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-autoplayNextEpisode", autoplay ? "YES" : "NO",
                               "-playback.nextUpDisplay", "extended", "-playback.mediaSegmentCountdown", "both",
                               "-playback.nextUpTimeout", String(timeoutSeconds * 1_000),
                               "-siloMediaSegmentActions", "intro:askToSkip,outro:askToSkip"]
        if route != .earlyDefault {
            app.launchArguments += ["-replace_skip_outro_with_next_up", route.usesEarlyCredits ? "YES" : "NO"]
        }
        app.launch()
        defer { app.terminate() }
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockResultFromSearch("PGS Handoff Series", item: stock.series, in: app)
        func tapCatalog(_ item: String) {
            let result = app.buttons["catalog.item." + item].firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
            result.tap()
        }
        func chooseDetails(_ identifier: String, _ title: String, _ selection: String) {
            let target = app.buttons[identifier].firstMatch
            for _ in 0..<5 where !target.isHittable { app.swipeUp() }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
            let sheet = app.navigationBars[title].firstMatch
            XCTAssertTrue(sheet.waitForExistence(timeout: 6), app.debugDescription)
            let choice = app.buttons[selection].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 6), app.debugDescription)
            choice.tap()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 6), app.debugDescription)
        }
        tapCatalog(stock.season)
        if mode == "ambiguous" {
            tapCatalog(stock.second.id)
            let saved = try XCTUnwrap(stock.second.textName)
            chooseDetails("detail.subtitles", "Subtitle Track", saved)
            XCTAssertEqual(app.buttons["detail.subtitles"].firstMatch.value as? String, saved)
            app.buttons["BackButton"].firstMatch.tap()
        }
        tapCatalog(stock.first.id)
        if mode == "ambiguous" { chooseDetails("detail.subtitles", "Subtitle Track", "Automatic") }
        chooseDetails("detail.audio", "Audio Track", stock.first.audioName)
        let audio = app.buttons["detail.audio"].firstMatch
        XCTAssertTrue(audio.label.contains("Japanese") || (audio.value as? String)?.contains("Japanese") == true)
        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        openPlayback(in: app)
        let nativePause = nativeTransport(in: app, paused: false).firstMatch
        let nativePlay = nativeTransport(in: app, paused: true).firstMatch
        func pause() {
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            XCTAssertTrue(nativePlay.isHittable, app.debugDescription)
        }
        pause()
        let original = try await wait("The original must start with its exact source and original EDL clock.") {
            $0.event == "start" && $0.item == stock.first.id
        }
        let originalSession = try XCTUnwrap(original.session)
        XCTAssertEqual(original.source, stock.first.source)
        XCTAssertEqual(original.method, "Transcode")
        XCTAssertEqual(original.ticks, Int64(stock.first.start * 10_000_000))
        let paused = try await wait("The original must remain paused in this session.") {
            $0.event == "progress" && $0.session == originalSession && $0.paused == true
        }
        try await assertCleanRendition(original, audio: stock.first.audio, in: receipt())

        func playerButton(_ identifier: String) -> XCUIElement {
            let control = app.buttons[identifier].firstMatch
            if !control.isHittable { tapPicture(in: app) }
            XCTAssertTrue(control.waitForExistence(timeout: 7), app.debugDescription)
            XCTAssertTrue(control.isHittable, app.debugDescription)
            return control
        }
        func pickCaption(_ title: String) {
            playerButton("playback.externalSubtitles").tap()
            let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 6), app.debugDescription)
            choice.tap()
        }
        pickCaption(stock.first.bitmapTitle)
        _ = try await wait("The original's authenticated exact embedded bitmap must be active before switching.") {
            $0.event == "subtitle" && $0.item == stock.first.id && $0.source == stock.first.source
                && $0.subtitleIndex == stock.first.bitmap && $0.authorized && $0.status == 200
        }
        try await assertExternalPGSPixels(.yellow, in: app)
        if mode == "off" {
            pickCaption("Off")
            try await assertExternalPGSPixels(nil, in: app)
        }

        let next = app.buttons["playback.next-up.play"].firstMatch
        func chooseNextUp() async throws {
            XCTAssertTrue(next.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(next.label.contains(stock.second.title) || app.staticTexts[stock.second.title].firstMatch.exists)
            let countdown = app.descendants(matching: .any)["playback.next-up.countdown"].firstMatch
            if autoplay {
                XCTAssertTrue(countdown.waitForExistence(timeout: 4), app.debugDescription)
                let remaining = try XCTUnwrap(countdown.label.split(separator: ":").last.flatMap { Int($0) })
                XCTAssertTrue((1...timeoutSeconds).contains(remaining), countdown.label)
                try await Task.sleep(for: .seconds(remaining) + .milliseconds(800))
            } else {
                XCTAssertFalse(countdown.exists)
                next.tap()
                try await Task.sleep(for: .milliseconds(350))
            }
        }

        if route == .episodes {
            playerButton("playback.episodes.open").tap()
            let current = app.buttons["playback.episodes.item.\(stock.first.id)"].firstMatch
            let target = app.buttons["playback.episodes.item.\(stock.second.id)"].firstMatch
            XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
            target.tap()
        } else {
            PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
        }
        if route.usesEarlyCredits {
            let creditsStart = try XCTUnwrap(stock.creditsStart)
            let creditsEnd = try XCTUnwrap(stock.creditsEnd)
            _ = try await wait("Stock must provide an authorized Outro on the exact original episode.") {
                $0.event == "segments" && $0.item == stock.first.id && $0.authorized && $0.status == 200
            }
            let skip = app.buttons["Skip Credits"].firstMatch
            if route == .earlyDefault {
                XCTAssertTrue(skip.waitForExistence(timeout: 12), app.debugDescription)
                XCTAssertFalse(next.exists)
            } else {
                XCTAssertTrue(next.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertFalse(skip.exists)
            }
            let beforePause = try await receipt().events.count
            pause()
            let inCredits = try await wait("The exact source must pause inside its original playable Outro.", after: beforePause) {
                $0.event == "progress" && $0.session == originalSession && $0.source == stock.first.source && $0.paused == true
                    && (creditsStart..<creditsEnd).contains($0.ticks ?? -1)
            }
            let beforeChoice = try await receipt().events
            expectOnlyOriginal(beforeChoice)
            XCTAssertFalse(beforeChoice.contains { $0.event.hasPrefix("stop") || $0.event == "watched" || $0.event == "encoderRelease" })

            if route == .earlyBack || route == .earlyDefault {
                try await assertExternalPGSPixels(.yellow, in: app)
                if route == .earlyBack {
                    let back = app.buttons["playback-close"].firstMatch
                    XCTAssertTrue(back.isHittable, app.debugDescription)
                    back.tap()
                    XCTAssertTrue(next.waitForNonExistence(timeout: 5), app.debugDescription)
                    XCTAssertFalse(skip.exists)
                    try await assertExternalPGSPixels(.yellow, in: app)
                    let dismissed = try await receipt().events
                    expectOnlyOriginal(dismissed)
                    XCTAssertFalse(dismissed.contains { $0.event.hasPrefix("stop") || $0.event == "watched" || $0.event == "encoderRelease" })
                    PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
                    let resumed = try await wait("After Back, Play must resume the same source and timestamp.", after: dismissed.count) {
                        $0.event == "progress" && $0.session == originalSession && $0.source == stock.first.source && $0.paused == false
                    }
                    XCTAssertEqual(Double(try XCTUnwrap(resumed.ticks)), Double(try XCTUnwrap(inCredits.ticks)), accuracy: 2_500_000)
                    XCTAssertFalse(next.exists)
                    pause()
                } else {
                    XCTAssertTrue(skip.isHittable, app.debugDescription)
                    skip.tap()
                    _ = try await wait("Default Skip Credits must mark just the original episode.") {
                        $0.event == "watched" && $0.item == stock.first.id && $0.authorized && $0.status == 200
                    }
                    let atOutroEnd = try await wait("Default Skip Credits must seek in the same original session.", after: beforeChoice.count) {
                        $0.event == "progress" && $0.session == originalSession && $0.source == stock.first.source
                            && ($0.ticks ?? -1) >= creditsEnd - 2_500_000
                    }
                    XCTAssertEqual(Double(try XCTUnwrap(atOutroEnd.ticks)), Double(creditsEnd), accuracy: 2_500_000)
                    XCTAssertFalse(next.exists)
                    try await assertExternalPGSPixels(.yellow, in: app)
                }
                try await assertCleanRendition(original, audio: stock.first.audio, in: receipt())
                await closeNativePlayer(in: app, returningTo: stock.first.title, checksClosePixels: true)
                let stopped = try await wait("Native Close should stop the exact original once.") {
                    $0.event == "stop" && $0.session == originalSession && $0.source == stock.first.source && $0.status == 204
                }
                _ = try await wait("Native Close should release the exact original encoder once.") {
                    $0.event == "encoderRelease" && $0.session == originalSession && $0.status == 204
                }
                if route == .earlyBack { XCTAssertLessThan(try XCTUnwrap(stopped.ticks), creditsEnd) }
                let final = try await receipt().events
                expectOnlyOriginal(final)
                XCTAssertEqual(final.filter { $0.event == "start" }.map(\.session), [originalSession])
                XCTAssertEqual(final.filter { $0.event == "stop" }.map(\.session), [originalSession])
                XCTAssertEqual(final.filter { $0.event == "encoderRelease" }.map(\.session), [originalSession])
                XCTAssertEqual(final.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex), [stock.first.bitmap])
                XCTAssertEqual(final.filter { $0.event == "watched" }.map(\.item), route == .earlyDefault ? [stock.first.id] : [])
                return
            }
            try await chooseNextUp()
        }
        let pendingStop = try await wait("The transition must hold the exact old authorized Stop.",
                                         timeout: route == .episodes ? .seconds(19) : .seconds(36)) {
            $0.event == "stopPending" && $0.item == stock.first.id && $0.source == stock.first.source && $0.session == originalSession
        }
        XCTAssertTrue(pendingStop.authorized)
        XCTAssertEqual(pendingStop.ticks, route == .episodes ? paused.ticks : stock.first.runtime)
        if route != .episodes && !route.usesEarlyCredits { try await chooseNextUp() }
        let heldStop = try await receipt().events
        expectOnlyOriginal(heldStop)
        XCTAssertFalse(heldStop.contains {
            $0.event == "stop" || $0.event == "encoderRelease" || (route.usesEarlyCredits && $0.event == "watched")
        })
        _ = try await receipt("release", method: "POST")

        if mode == "refused" && route == .episodes {
            _ = try await wait("A refused original Stop must keep the first item active.") {
                $0.event == "stop" && $0.session == originalSession && $0.status == 409
            }
            let alert = app.alerts["Playback Unavailable"].firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            alert.buttons["OK"].tap()
            try await assertExternalPGSPixels(.yellow, in: app)
            let beforeResume = try await receipt().events
            expectOnlyOriginal(beforeResume)
            XCTAssertFalse(beforeResume.contains { $0.event == "encoderRelease" })
            PlaybackChromeUITests.tapNativeTransport(nativePlay, until: nativePause, in: app)
            _ = try await wait("After the alert, native Play can continue the exact old session.", after: beforeResume.count) {
                $0.event == "progress" && $0.session == originalSession && $0.source == stock.first.source && $0.paused == false
            }
            pause()
            await closeNativePlayer(in: app, returningTo: stock.first.title, checksClosePixels: true)
            _ = try await wait("Native Close should get an accepted Stop on the still-active original.") {
                $0.event == "stop" && $0.session == originalSession && $0.status == 204
            }
            _ = try await wait("Native Close should get one accepted cleanup of the old encoder.") {
                $0.event == "encoderRelease" && $0.session == originalSession && $0.status == 204
            }
            let final = try await receipt().events
            expectOnlyOriginal(final)
            XCTAssertEqual(final.filter { $0.event == "start" }.map(\.session), [originalSession])
            XCTAssertEqual(final.filter { $0.event == "stop" }.map(\.status), [409, 204])
            XCTAssertEqual(final.filter { $0.event == "encoderRelease" }.map(\.status), [204])
            return
        }

        _ = try await wait("The exact old encoder release should be pending after the Stop response.") {
            $0.event == "encoderPending" && $0.session == originalSession && $0.authorized
        }
        let heldEncoder = try await receipt().events
        let stopStatus = mode == "refused" ? 409 : 204
        XCTAssertTrue(heldEncoder.contains { $0.event == "stop" && $0.session == originalSession && $0.status == stopStatus })
        expectOnlyOriginal(heldEncoder)
        XCTAssertFalse(heldEncoder.contains { $0.event == "encoderRelease" })
        _ = try await receipt("release-encoder", method: "POST")
        _ = try await wait("The exact old encoder result must be observed.") {
            $0.event == "encoderRelease" && $0.session == originalSession && $0.status == (mode == "release-refused" ? 409 : 204)
        }
        if ["refused", "release-refused"].contains(mode) {
            let alert = app.alerts["Playback Unavailable"].firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            alert.buttons["Close Player"].tap()
            XCTAssertTrue(play.waitForExistence(timeout: 8))
            let final = try await receipt().events
            expectOnlyOriginal(final)
            XCTAssertEqual(final.filter { $0.event == "start" }.map(\.session), [originalSession])
            XCTAssertEqual(final.filter { $0.event == "stop" }.map(\.status), [stopStatus])
            XCTAssertEqual(final.filter { $0.event == "encoderRelease" }.map(\.status), [mode == "release-refused" ? 409 : 204])
            return
        }

        let successor = try await wait("The selected edition alone should start at the successor EDL position.") {
            $0.event == "start" && $0.item == stock.second.id
        }
        let nextSession = try XCTUnwrap(successor.session)
        XCTAssertNotEqual(nextSession, originalSession)
        XCTAssertEqual(successor.source, stock.second.source)
        XCTAssertEqual(successor.method, "Transcode")
        XCTAssertEqual(successor.ticks, Int64(stock.second.start * 10_000_000))
        pause()
        _ = try await wait("The same successor must pause on its original source clock.") {
            $0.event == "progress" && $0.session == nextSession && $0.paused == true
        }
        try await assertExternalPGSPixels(mode == "accepted" ? .green : nil, in: app)
        XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
        try await assertCleanRendition(successor, audio: stock.second.audio, in: receipt())
        await closeNativePlayer(in: app, returningTo: stock.first.title, checksClosePixels: true)
        _ = try await wait("Native Close should get one exact accepted successor Stop.") {
            $0.event == "stop" && $0.session == nextSession && $0.source == stock.second.source && $0.status == 204
        }
        _ = try await wait("Native Close should get one accepted successor encoder release.") {
            $0.event == "encoderRelease" && $0.session == nextSession && $0.status == 204
        }
        let final = try await receipt().events
        let acceptedStop = try XCTUnwrap(final.firstIndex { $0.event == "stop" && $0.session == originalSession && $0.status == 204 })
        let acceptedRelease = try XCTUnwrap(final.firstIndex { $0.event == "encoderRelease" && $0.session == originalSession && $0.status == 204 })
        let successorActivity = try XCTUnwrap(final.firstIndex { $0.item == stock.second.id })
        XCTAssertLessThan(acceptedStop, acceptedRelease)
        XCTAssertLessThan(acceptedRelease, successorActivity)
        XCTAssertEqual(final.filter { $0.event == "start" }.map(\.session), [originalSession, nextSession])
        XCTAssertEqual(final.filter { $0.event == "stop" }.map(\.session), [originalSession, nextSession])
        XCTAssertEqual(final.filter { $0.event == "encoderRelease" }.map(\.session), [originalSession, nextSession])
        XCTAssertEqual(final.filter { $0.item == stock.second.id && $0.event == "negotiate" }.count, 1)
        let newReads = final.filter { $0.item == stock.second.id && $0.event == "subtitle" }
        XCTAssertEqual(newReads.map(\.subtitleIndex), ["accepted", "unavailable"].contains(mode) ? [stock.second.bitmap] : [])
        XCTAssertTrue(newReads.allSatisfy { $0.source == stock.second.source && $0.status == (mode == "unavailable" ? 404 : 200) })
        XCTAssertFalse(final.contains { $0.source == stock.otherSource || !$0.authorized })

        if ["accepted", "ambiguous", "off"].contains(mode) {
            let back = app.buttons["BackButton"].firstMatch
            XCTAssertTrue(back.isHittable, app.debugDescription)
            back.tap()
            tapCatalog(stock.second.id)
            let details = app.buttons["detail.subtitles"].firstMatch
            XCTAssertTrue(details.waitForExistence(timeout: 6), app.debugDescription)
            let expected = mode == "ambiguous" ? try XCTUnwrap(stock.second.textName) : "Automatic"
            XCTAssertEqual(details.value as? String, expected, "An in-player handoff must retain the ordinary Details choice.")
        }
    }

    private enum IPhoneBitmapCueColor: String {
        case yellow, green
    }

    @MainActor
    private func assertExternalPGSPixels(_ expected: IPhoneBitmapCueColor?, in app: XCUIApplication,
                                         appRendered: Bool = true, timeout: Duration = .seconds(6), stage: String? = nil) async throws {
        let deadline = ContinuousClock.now + timeout
        let bitmap = app.images["playback.subtitleBitmap"].firstMatch
        repeat {
            let screenshot = app.screenshot()
            let image = try XCTUnwrap(screenshot.image.cgImage)
            let width = 160, height = 320
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            XCTAssertTrue(drawn)
            var yellow = 0, green = 0, magenta = 0
            for y in 100..<220 {
                for x in 25..<135 {
                    let index = (y * width + x) * 4
                    let r = pixels[index], g = pixels[index + 1], b = pixels[index + 2]
                    let mixedIntoVideo = !appRendered && r > 100 && g > 100
                        && min(Int(r), Int(g)) > Int(b) + 60 && abs(Int(r) - Int(g)) < 45
                    if (r > 185 && g > 145 && b < 95) || mixedIntoVideo { yellow += 1 }
                    if g > 165 && r < 105 && b < 115 { green += 1 }
                    if r > 160 && b > 160 && g < 100 { magenta += 1 }
                }
            }
            let matches: Bool
            switch expected {
            case .yellow: matches = bitmap.exists == appRendered && yellow > 15 && green < 8 && magenta < 8
            case .green: matches = bitmap.exists == appRendered && green > 15 && yellow < 8 && magenta < 8
            case nil: matches = !bitmap.exists && yellow < 8 && green < 8 && magenta < 8
            }
            if matches {
                if let stage {
                    print("iPhone stock embedded PGS \(stage) showed \(yellow) yellow and \(green) green pixels.")
                }
                attach(screenshot, named: stage ?? "Selected-edition PGS \(expected?.rawValue ?? "Off")")
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        } while ContinuousClock.now < deadline
        attach(app.screenshot(), named: "iPhone PGS color mismatch")
        XCTFail("Expected the real selected-edition PGS picture to show \(expected?.rawValue ?? "no caption pixels").")
    }

    @MainActor
    private func openStockTitle(in app: XCUIApplication, address: URL, username: String, password: String,
                                library: String, item: String) {
        signInToStockJellyfin(in: app, address: address, username: username, password: password)
        openStockTab("Libraries", in: app)
        let archive = app.buttons["catalog.library." + library]
        XCTAssertTrue(archive.waitForExistence(timeout: 10), app.debugDescription)
        archive.tap()
        let title = app.buttons["catalog.item." + item].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        title.tap()
    }

    @MainActor
    private func signInToStockJellyfin(in app: XCUIApplication, address: URL, username: String, password: String) {
        for (field, value) in [(app.textFields["login.address"], address.absoluteString),
                               (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            for _ in 0..<4 where !field.isHittable { app.swipeUp() }
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        for _ in 0..<4 where !signIn.isHittable { app.swipeUp() }
        signIn.tap()
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"]
        if postponePassword.waitForExistence(timeout: 4) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.isHittable {
                postponePassword.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
    }

    @MainActor
    private func openStockResultFromSearch(_ title: String, item: String, in app: XCUIApplication) {
        openStockTab("Search", in: app)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
        search.tap()
        search.typeText(title)
        let result = app.buttons["catalog.item.\(item)"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
        result.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch.waitForExistence(timeout: 8),
                      "The exact applicable title should open from Search.")
    }

    @MainActor
    private func openStockTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        let window = app.windows.firstMatch
        let destination = app.navigationBars[name]
        for _ in 0..<4 {
            if destination.exists { break }
            let frame = tab.frame
            window.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)
            ).tap()
            if destination.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(destination.exists, app.debugDescription)
    }

    @MainActor
    private func openPlayback(in app: XCUIApplication) {
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        play.tap()
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    private func openPlaybackInfo(in app: XCUIApplication, chrome: TouchChrome, resolution: String) {
        attach(app.screenshot(), named: "Native playback controls before opening Playback Info")
        tap(chrome.info, in: app)
        XCTAssertTrue(app.navigationBars["Playback Info"].waitForExistence(timeout: 8), app.debugDescription)
        let rows = app.descendants(matching: .any)
        let method = rows["playback.information.method"].firstMatch
        let codec = rows["playback.information.videoCodec"].firstMatch
        XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(method.value as? String, "Direct Play")
        XCTAssertTrue(codec.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(codec.value as? String, "H.264")
        XCTAssertEqual(rows["playback.information.videoResolution"].firstMatch.value as? String, resolution)
    }

    @MainActor
    private func nativeTransport(in app: XCUIApplication, paused: Bool) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", paused ? "Play" : "Pause"))
    }

    @MainActor
    private func visibleChrome(in app: XCUIApplication, paused: Bool) -> TouchChrome? {
        let native = nativeTransport(in: app, paused: paused)
        let close = app.playerCloseControl
        let info = app.buttons["playback.information.open"]
        let transport = native.firstMatch
        guard close.exists, info.exists, transport.exists else { return nil }
        let chrome = TouchChrome(close: close.frame, transport: transport.frame, info: info.frame)
        guard let pixels = app.screenshot().image.cgImage,
              chrome.frames.allSatisfy({ app.showsPlaybackControl(in: $0, screenshot: pixels) }) else { return nil }
        return chrome
    }

    @MainActor
    private func waitForInitialChrome(in app: XCUIApplication) throws -> TouchChrome {
        if let chrome = visibleChrome(in: app, paused: false) { return chrome }
        let pause = nativeTransport(in: app, paused: false).firstMatch
        if !pause.exists || !pause.isHittable { tapPicture(in: app) }
        return try waitForChrome(in: app, paused: false)
    }

    @MainActor
    private func waitForChrome(in app: XCUIApplication, paused: Bool) throws -> TouchChrome {
        var chrome: TouchChrome?
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            chrome = self.visibleChrome(in: app, paused: paused)
            return chrome != nil
        }, object: nil)
        let result = XCTWaiter.wait(for: [visible], timeout: 5)
        if result != .completed {
            attach(app.screenshot(), named: "Playback controls at the reveal deadline")
        }
        XCTAssertEqual(result, .completed,
                       "Native Close and \(paused ? "Play" : "Pause") should be visible together with Playback Info.")
        let shown = try XCTUnwrap(chrome)
        let close = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["playback-close", "Close Button"]))
        XCTAssertEqual(close.allElementsBoundByIndex.filter(\.isHittable).count, 1)
        XCTAssertEqual(nativeTransport(in: app, paused: paused).allElementsBoundByIndex.filter(\.isHittable).count, 1)
        XCTAssertFalse(nativeTransport(in: app, paused: !paused).allElementsBoundByIndex.contains(where: \.isHittable))
        XCTAssertEqual(app.buttons.matching(identifier: "playback.information.open").allElementsBoundByIndex.filter(\.isHittable).count, 1)
        return shown
    }

    @MainActor
    private func returnFromPlaybackInfo(in app: XCUIApplication, before: TouchChrome, paused: Bool) throws -> TouchChrome {
        let sheet = app.navigationBars["Playback Info"]
        sheet.buttons["Done"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8), app.debugDescription)
        let immediatelyAfter = app.screenshot()
        let pixels = try XCTUnwrap(immediatelyAfter.image.cgImage)
        let afterDone = before.frames.map { app.showsPlaybackControl(in: $0, screenshot: pixels) }
        let closeExists = app.playerCloseControl.exists
        attach(immediatelyAfter, named: "After Done, optical Close/transport/Info \(afterDone), accessibility Close \(closeExists)")

        if paused {
            if visibleChrome(in: app, paused: true) == nil { tapPicture(in: app) }
            return try waitForChrome(in: app, paused: true)
        }

        // Check a tap on return, then let the controls complete their normal idle cycle for the second tap.
        if !afterDone[0], !afterDone[1] {
            tapPicture(in: app)
            _ = try waitForChrome(in: app, paused: false)
            attach(app.screenshot(), named: "First picture tap immediately after Done")
            XCTAssertFalse(afterDone[2], "The app's action row should be hidden when both native controls are hidden after Done.")
        }
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let pixels = app.screenshot().image.cgImage else { return false }
            return before.frames.allSatisfy { !app.showsPlaybackControl(in: $0, screenshot: pixels) }
        }, object: nil)
        let result = XCTWaiter.wait(for: [hidden], timeout: 8)
        if result != .completed {
            let remaining = app.screenshot()
            let optical = remaining.image.cgImage.map { pixels in
                before.frames.map { app.showsPlaybackControl(in: $0, screenshot: pixels) }
            }
            attach(remaining, named: "Chrome at idle deadline, optical Close/transport/Info \(optical ?? [])")
        }
        XCTAssertEqual(result, .completed,
                       "Native transport, Close, and the Info action should all be visually hidden before the picture tap.")
        attach(app.screenshot(), named: "Native playback chrome fully hidden")
        tapPicture(in: app)
        let shown = try waitForChrome(in: app, paused: paused)
        attach(app.screenshot(), named: "Native playback chrome after one picture tap")
        return shown
    }

    @MainActor
    private func closeNativePlayer(in app: XCUIApplication, returningTo title: String,
                                   checksClosePixels: Bool = false, scrollsToReturnedTitle: Bool = false) async {
        let close = app.buttons["Close Button"].firstMatch
        if !close.exists {
            tapPicture(in: app)
            XCTAssertTrue(close.waitForExistence(timeout: 5), app.debugDescription)
        }
        XCTAssertTrue(close.isHittable, app.debugDescription)
        if checksClosePixels {
            XCTAssertTrue(app.showsPlaybackControl(in: close.frame), "The native Close control should be visible.")
        }
        close.tap()
        let detailTitle = app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch
        if scrollsToReturnedTitle {
            XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(close.waitForNonExistence(timeout: 5), app.debugDescription)
            for _ in 0..<4 {
                if detailTitle.exists && app.showsPlaybackControl(in: detailTitle.frame) { break }
                app.swipeDown(velocity: .fast)
            }
        }
        let visibleDetails = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            detailTitle.exists && app.showsPlaybackControl(in: detailTitle.frame)
        }, object: nil)
        let result = await XCTWaiter.fulfillment(of: [visibleDetails], timeout: 8)
        if result != .completed {
            attach(app.screenshot(), named: "Picture after one tap on the native Close element")
        }
        XCTAssertEqual(result, .completed, "Native Close should visibly return to the exact title.")
        XCTAssertTrue(app.buttons["detail.play"].exists, app.debugDescription)
        attach(app.screenshot(), named: "Visually verified title after tapping native Close")
    }

    @MainActor
    private func tapPicture(in app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41)).tap()
    }

    @MainActor
    private func tap(_ frame: CGRect, in app: XCUIApplication) {
        let viewport = app.frame
        XCTAssertTrue(viewport.contains(CGPoint(x: frame.midX, y: frame.midY)))
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - viewport.minX, dy: frame.midY - viewport.minY)).tap()
    }

    private func attach(_ screenshot: XCUIScreenshot, named name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif

#if os(tvOS)
final class PlaybackInformationUITests: XCTestCase {
    private struct Event: Decodable {
        let event: String
        let item: String
        let source: String?
        let session: String?
        let ticks: Int64?
        let paused: Bool?
        let method: String?
        let status: Int
        let authorized: Bool
        let videoStreamCopy: String?
        let offeredVideoCodec: String?
        let subtitleIndex: Int?
        let requestedSubtitleIndex: Int?
        let editionSources: [String]?
        let requestedAudioIndex: Int?
        let allowsDirectPlay: Bool?
        let captionViewer: String?
        let hlsSubtitleIndex: Int?
        let hlsSubtitleMethod: String?
        let hlsAudioIndex: Int?
    }

    // The pinned TV OSD can hide its optional Zoom action while the saved framing still applies.
    @MainActor
    func testStockJellyfinPlayerButtonsKeepsNativeVideoFraming() async throws {
        try await verifyStockJellyfinStandaloneMovie(.playerZoom)
    }

    // Translates the pinned TV OSD test that removing Speed preserves the other transport controls.
    @MainActor
    func testStockJellyfinPlayerButtonsControlOnlyNativeSpeed() async throws {
        try await verifyStockJellyfinStandaloneMovie(.playerButtons)
    }

    // Translates the pinned Apple TV OSD tests for hidden controls and paused-only clickpad seeking.
    @MainActor
    func testStockJellyfinClickpadPolicyPreservesTheSelectedEDLSource() async throws {
        try await verifyStockJellyfinStandaloneMovie(.clickpad)
    }

    // Translates the pinned native VOD Previous and Next and the playback core's chapter grace test.
    @MainActor
    func testStockJellyfinStandaloneMovieChapterControlsPreserveTheSelectedEDLSource() async throws {
        try await verifyStockJellyfinStandaloneMovie(.chapters)
    }

    @MainActor
    func testStockJellyfinAppleTVFavoriteChangesOnlyThePlayingTitle() async throws {
        try await verifyStockJellyfinStandaloneMovie(.favorite)
    }

    @MainActor
    func testStockJellyfinAppleTVCastOpensOnlyTheSelectedPersonAfterTheOriginalStop() async throws {
        try await verifyStockJellyfinStandaloneMovie(.cast)
    }

    // Translates the pinned episode/season/series cast merge into the stock native TV player flow.
    @MainActor
    func testStockAppleTVEpisodeCastKeepsTheOwnedEpisodeAndOpensTheExactInheritedPerson() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let data = environment["MOONFIN_TV_EPISODE_CAST_STOCK"]?.data(using: .utf8),
              let mode = environment["MOONFIN_TV_EPISODE_CAST_MODE"] else {
            throw XCTSkip("Run with the disposable stock Apple TV Jellyfin Episode Cast fixture.")
        }
        struct Stock: Decodable {
            let library: String
            let series: String
            let season: String
            let episode: String
            let source: String
            let guest: String
            let director: String
            let seasonActor: String
            let seriesActor: String
        }
        struct Receipt: Decodable {
            struct Parent: Decodable {
                let parent: String
                let authorized: Bool
                let status: Int
            }
            struct CastActivity: Decodable {
                let kind: String
                let id: String?
                let status: Int?
                let authorized: Bool?
                let stopAccepted: Bool?
            }
            let events: [Event]
            let parentEvents: [Parent]
            let castEvents: [CastActivity]
        }
        func fixture(_ path: String, method: String = "GET") async throws -> Data {
            var request = URLRequest(url: address.appending(path: "fixture/\(path)"))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func receipt() async throws -> Receipt {
            try await JSONDecoder().decode(Receipt.self, from: fixture("state"))
        }
        func wait(_ description: String, matching predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(18)
            var state = try await receipt()
            while !predicate(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(170))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), description)
            return state
        }
        let stock = try JSONDecoder().decode(Stock.self, from: data)
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-autoplayNextEpisode", "NO"]
        app.launch()
        defer { app.terminate() }

        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus || control.otherElements.firstMatch.exists && control.otherElements.firstMatch.hasFocus)
        }
        func select(_ target: XCUIElement, _ directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(target, in: app, remote: remote, moving: directions)
        }
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        let library = element("catalog.library.\(stock.library)")
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        select(library, [.down, .down, .right, .down, .right])
        let down = Array(repeating: XCUIRemote.Button.down, count: 8)
        for id in [stock.series, stock.season, stock.episode] {
            select(element("catalog.item.\(id)"), down)
        }
        _ = try await fixture("episode-cast-arm", method: "POST")
        select(app.buttons["detail.play"].firstMatch, [.up, .left, .up])
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let start = try await wait("The authorized episode starts at the original EDL opening.") {
            $0.events.contains { $0.event == "start" && $0.item == stock.episode && $0.source == stock.source }
        }
        let started = try XCTUnwrap(start.events.first { $0.event == "start" })
        XCTAssertTrue(started.authorized)
        XCTAssertEqual(started.status, 204)
        XCTAssertEqual(started.ticks, 40_000_000)
        XCTAssertEqual(started.method, "DirectPlay")
        let active = try XCTUnwrap(started.session)
        func original(_ event: Event) -> Bool {
            event.authorized && event.item == stock.episode && event.source == stock.source && event.session == active
        }
        func acceptedStop(_ event: Event) -> Bool {
            event.event == "stop" && event.status == 204 && original(event)
        }
        if mode == "stale" {
            _ = try await wait("The exact authorized Season read is held during the original playback.") {
                $0.parentEvents.contains { $0.parent == "season" && $0.authorized && $0.status == 0 }
            }
            for _ in 0..<3 where close.exists { remote.press(.menu) }
            XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
            _ = try await wait("The original playback must stop before the held response returns.") {
                $0.events.contains(where: acceptedStop)
            }
            _ = try await fixture("episode-cast-parent-release", method: "POST")
            _ = try await wait("The test released the exact held Season failure.") {
                $0.parentEvents.contains { $0.parent == "season" && $0.authorized && $0.status == 503 }
            }
            try await Task.sleep(for: .milliseconds(750))
            let detached = try await receipt()
            XCTAssertEqual(detached.parentEvents.map(\.parent), ["season", "season"])
            XCTAssertTrue(detached.castEvents.isEmpty)
            XCTAssertEqual(detached.events.filter { $0.event == "stop" }.count, 1)
            return
        }

        _ = try await wait("Playback moves beyond the EDL opening before pausing.") {
            $0.events.contains { original($0) && $0.event == "progress" && $0.paused == false && ($0.ticks ?? 0) > 40_000_000 }
        }
        remote.press(.playPause)
        let paused = try await wait("Native Play/Pause pauses the original episode.") {
            $0.events.contains { original($0) && $0.event == "progress" && $0.paused == true }
        }
        let pause = try XCTUnwrap(paused.events.last { original($0) && $0.event == "progress" && $0.paused == true })
        let usesSeries = ["fallback", "wrong-parent"].contains(mode)
        let inheritedID = usesSeries ? stock.seriesActor : stock.seasonActor
        let omittedID = usesSeries ? stock.seasonActor : stock.seriesActor
        let inheritedRole = usesSeries ? "Series Investigator" : "Season Captain"
        let personName = usesSeries ? "Episode Cast Series Actor" : "Episode Cast Season Actor"
        let child = app.buttons.matching(identifier: "playback.cast.person.\(stock.guest)")
        let inherited = app.buttons.matching(identifier: "playback.cast.person.\(inheritedID)")
        let director = app.buttons.matching(identifier: "playback.cast.person.\(stock.director)")
        func openContentTab(_ title: String, content: XCUIElement) {
            let speed = app.cells["Playback Speed"].firstMatch
            let tabs = app.collectionViews["AVInfoMenuCollection"].cells
            if !speed.exists { remote.press(.up) }
            XCTAssertTrue(speed.waitForExistence(timeout: 8), app.debugDescription)
            for direction in [XCUIRemote.Button.down, .down, .up, .down, .up]
                where !content.exists && !tabs.allElementsBoundByIndex.contains(where: focused) {
                remote.press(direction)
            }
            let target = tabs.containing(.staticText, identifier: title).firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 8), "The exact playing episode must expose the native \(title) tab.")
            for _ in 0..<6 where !content.exists && !focused(target) {
                guard let activeTab = tabs.allElementsBoundByIndex.first(where: focused) else { break }
                remote.press(activeTab.frame.midX < target.frame.midX ? .right : .left)
            }
            if !content.exists && focused(target) { remote.press(.select) }
            XCTAssertTrue(content.waitForExistence(timeout: 8), app.debugDescription)
        }
        func openCast() {
            openContentTab("Cast & Crew", content: child.firstMatch)
            XCTAssertEqual(child.count, 1)
            XCTAssertTrue(child.firstMatch.label.contains("Visiting Analyst (Guest Star)"))
            XCTAssertTrue(inherited.firstMatch.exists && inherited.firstMatch.label.contains(inheritedRole))
            XCTAssertTrue(director.firstMatch.exists && director.firstMatch.label.contains("Episode Director"))
            XCTAssertFalse(app.buttons["playback.cast.person.\(omittedID)"].firstMatch.exists)
            XCTAssertLessThan(child.firstMatch.frame.midX, inherited.firstMatch.frame.midX)
            XCTAssertLessThan(inherited.firstMatch.frame.midX, director.firstMatch.frame.midX)
        }
        openCast()
        for direction in [XCUIRemote.Button.down, .right, .down, .right, .right] where !focused(inherited.firstMatch) {
            remote.press(direction)
        }
        XCTAssertTrue(focused(inherited.firstMatch), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(child.firstMatch.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
        let afterBack = try await receipt()
        XCTAssertTrue(afterBack.castEvents.isEmpty)
        XCTAssertFalse(afterBack.events.contains { $0.event == "stop" })
        XCTAssertEqual(afterBack.events.last { original($0) && $0.event == "progress" }?.ticks, pause.ticks)
        remote.press(.playPause)
        let moving = try await wait("The first Play/Pause after Cast Back resumes the same exact episode.") {
            $0.events.dropFirst(afterBack.events.count).contains {
                original($0) && $0.event == "progress" && $0.paused == false && ($0.ticks ?? 0) >= (pause.ticks ?? 0)
            }
        }
        remote.press(.playPause)
        _ = try await wait("Repeated Play/Pause pauses the same exact episode.") {
            $0.events.dropFirst(moving.events.count).contains { original($0) && $0.event == "progress" && $0.paused == true }
        }
        let subtitles = element("playback.captions.primary")
        openContentTab("External Subtitles", content: subtitles)
        remote.press(.menu)
        XCTAssertTrue(subtitles.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
        openCast()
        select(inherited.firstMatch, [.down, .right, .down, .right, .right])
        let held = try await wait("Opening the inherited Person holds Stop for the original playback.") {
            $0.castEvents.contains { $0.kind == "stopPending" }
        }
        XCTAssertEqual(held.castEvents.map(\.kind), ["stopPending"])
        XCTAssertTrue(close.exists)
        if mode == "refused" {
            let refusal = try await wait("The controlled refusal applies to the original authorized episode Stop.") {
                $0.events.contains { original($0) && $0.event == "stop" && $0.status == 409 }
            }
            XCTAssertEqual(refusal.castEvents.map(\.kind), ["stopPending"])
            XCTAssertTrue(element("playback.cast.stopRefused").waitForExistence(timeout: 8))
            XCTAssertTrue(inherited.firstMatch.exists && close.exists)
            remote.press(.menu)
            XCTAssertTrue(child.firstMatch.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
            for _ in 0..<3 where close.exists { remote.press(.menu) }
            XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
            let retired = try await wait("Explicit Close accepts one Stop for the original episode after refusal.") {
                $0.events.contains(where: acceptedStop)
            }
            XCTAssertEqual(retired.events.filter { $0.event == "stop" }.map(\.status), [409, 204])
            XCTAssertEqual(retired.events.filter { $0.event == "start" }.count, 1)
            XCTAssertEqual(retired.castEvents.map(\.kind), ["stopPending"])
            return
        }
        XCTAssertFalse(held.events.contains { $0.event == "stop" })
        _ = try await fixture("release", method: "POST")
        let finished = try await wait("The exact inherited Person is fetched only after the accepted original Stop.") {
            $0.castEvents.contains { $0.kind == "person" }
        }
        XCTAssertTrue(app.staticTexts[personName].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(finished.parentEvents.map(\.parent), usesSeries ? ["season", "series"] : ["season"])
        XCTAssertEqual(finished.parentEvents.map(\.status), mode == "fallback" ? [503, 200] : usesSeries ? [200, 200] : [200])
        XCTAssertTrue(finished.parentEvents.allSatisfy(\.authorized))
        let person = try XCTUnwrap(finished.castEvents.last)
        XCTAssertEqual(finished.castEvents.map(\.kind), ["stopPending", "person"])
        XCTAssertEqual(person.id, inheritedID)
        XCTAssertEqual(person.status, 200)
        XCTAssertEqual(person.authorized, true)
        XCTAssertEqual(person.stopAccepted, true)
        XCTAssertEqual(finished.events.filter { $0.event == "stop" }.count, 1)
        XCTAssertEqual(finished.events.filter(acceptedStop).count, 1)
        XCTAssertEqual(finished.events.filter { $0.event == "start" }.count, 1)
    }

    // A stock lightweight episode list omits People. The active successor must still show its own credits.
    @MainActor
    func testStockAppleTVQueueShowsTheExactSuccessorEpisodeCast() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let data = environment["MOONFIN_TV_QUEUED_CAST_STOCK"]?.data(using: .utf8),
              let mode = environment["MOONFIN_TV_QUEUED_CAST_MODE"] else {
            throw XCTSkip("Run with the disposable Apple TV stock Jellyfin queued cast fixture.")
        }
        struct Stock: Decodable {
            struct Episode: Decodable {
                let id: String
                let source: String
                let actor: String
                let crew: String
                let runtime: Int64
                let opening: Int64
            }
            let library: String
            let series: String
            let season: String
            let first: Episode
            let second: Episode
            let parent: String
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let kind: String
                let status: Int
                let authorized: Bool
                let afterOriginalStop: Bool
                let afterSuccessorStop: Bool
            }
            struct HeldStop: Decodable {
                let episode: String
                let session: String
                let ticks: Int64
            }
            let events: [Event]
            let catalog: [Read]
            let heldStops: [HeldStop]
        }
        func fixture(_ path: String, method: String = "GET") async throws -> Data {
            var request = URLRequest(url: address.appending(path: "fixture/\(path)"))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (body, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return body
        }
        func receipt() async throws -> Receipt {
            try await JSONDecoder().decode(Receipt.self, from: fixture("state"))
        }
        func wait(_ message: String, timeout: Duration = .seconds(18), matching predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            var state = try await receipt()
            while !predicate(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), message)
            return state
        }

        let stock = try JSONDecoder().decode(Stock.self, from: data)
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let automatic = mode == "autoplay"
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-autoplayNextEpisode", automatic ? "YES" : "NO",
                               "-playback.nextUpDisplay", "extended", "-playback.nextUpTimeout", automatic ? "9000" : "0",
                               "-replace_skip_outro_with_next_up", "NO"]
        app.launch()
        defer { app.terminate() }

        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func focus(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus || control.otherElements.firstMatch.exists && control.otherElements.firstMatch.hasFocus)
        }
        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(control, in: app, remote: remote, moving: directions)
        }
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        let library = element("catalog.library.\(stock.library)")
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        select(library, moving: [.down, .down, .right, .down, .right])
        let down = Array(repeating: XCUIRemote.Button.down, count: 8)
        for item in [stock.series, stock.season, stock.first.id] {
            select(element("catalog.item.\(item)"), moving: down)
        }
        _ = try await fixture("cast-arm", method: "POST")
        select(app.buttons["detail.play"].firstMatch, moving: [.up, .left, .up])
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)

        func matches(_ event: Event, episode: Stock.Episode, session: String? = nil) -> Bool {
            event.authorized && event.item == episode.id && event.source == episode.source
                && (session == nil || event.session == session)
        }
        let beginning = try await wait("The authorized original starts on its distinct EDL source clock.") {
            $0.events.contains { $0.event == "start" && matches($0, episode: stock.first) }
        }
        let first = try XCTUnwrap(beginning.events.first { $0.event == "start" })
        let firstSession = try XCTUnwrap(first.session)
        XCTAssertEqual(first.ticks, stock.first.opening)
        XCTAssertEqual(first.method, "DirectPlay")
        let originalCast = try await wait("The original player reads the exact Season cast before the transition.") {
            $0.catalog.contains { $0.kind == "season" && $0.authorized && $0.status == 200 && !$0.afterOriginalStop }
        }

        func selectTransport(_ title: String) {
            let target = app.cells[title].firstMatch
            let controls = [target, app.cells["Playback Options"].firstMatch, app.cells["Playback Speed"].firstMatch,
                            app.cells["AVLegibleSettings"].firstMatch, app.cells["AVAudibleSettings"].firstMatch]
            for direction in [XCUIRemote.Button.up, .up, .down, .up] where !controls.contains(where: focus) {
                remote.press(direction)
            }
            XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<8 where !focus(target) {
                guard let focusedControl = controls.first(where: focus) else { break }
                remote.press(focusedControl.frame.midX < target.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focus(target), app.debugDescription)
            remote.press(.select)
        }
        let next = app.buttons["playback.next-up.play"].firstMatch
        if mode == "manual" {
            remote.press(.playPause)
            _ = try await wait("The exact original episode is paused before opening Episodes.") {
                $0.events.contains { $0.event == "progress" && matches($0, episode: stock.first, session: firstSession) && $0.paused == true }
            }
            selectTransport("Episodes")
            let row = element("playback.episodes.item.\(stock.second.id)")
            select(row, moving: down)
        } else if mode != "refused" {
            XCTAssertTrue(next.waitForExistence(timeout: 40), app.debugDescription)
            XCTAssertTrue(next.label.contains("Queued Cast Successor"), next.label)
            if automatic {
                let timer = app.staticTexts["playback.next-up.countdown"].firstMatch
                XCTAssertTrue(timer.waitForExistence(timeout: 4), app.debugDescription)
            } else {
                XCTAssertTrue(next.hasFocus, app.debugDescription)
                remote.press(.select)
            }
        }

        let held = try await wait("Transition first requests the exact viewer's original Stop.", timeout: .seconds(40)) {
            $0.heldStops.contains { $0.episode == "first" && $0.session == firstSession }
        }
        let requestedStop = try XCTUnwrap(held.heldStops.first)
        if mode != "manual" { XCTAssertEqual(requestedStop.ticks, stock.first.runtime) }
        if automatic { try await Task.sleep(for: .seconds(10)) }
        let blocked = try await receipt()
        XCTAssertFalse(blocked.events.contains { $0.item == stock.second.id }, "No successor negotiation, EDL, media or reporting while old Stop is held.")
        XCTAssertFalse(blocked.catalog.contains { $0.kind.hasSuffix("Person") || $0.afterOriginalStop })
        XCTAssertEqual(blocked.catalog.filter { $0.kind == "season" || $0.kind == "series" }.count,
                       originalCast.catalog.filter { $0.kind == "season" || $0.kind == "series" }.count,
                       "A held Stop must not start successor parent cast lookups.")
        XCTAssertEqual(blocked.catalog.filter { $0.kind == "successor" }.count, mode == "manual" ? 1 : 0,
                       "Only explicit Episodes confirmation may read the exact detail before the successor is adopted.")

        if mode == "refused" {
            let refused = try await wait("Controlled refusal applies only to the exact original Stop.") {
                $0.events.contains { $0.event == "stop" && matches($0, episode: stock.first, session: firstSession) && $0.status == 409 }
            }
            XCTAssertEqual(refused.events.filter { $0.event == "start" }.count, 1)
            XCTAssertFalse(refused.catalog.contains { $0.kind == "successor" || $0.kind.hasSuffix("Person") })
            let alert = app.alerts["Playback Unavailable"].firstMatch
            if !alert.exists {
                XCTAssertTrue(next.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(next.hasFocus, app.debugDescription)
                remote.press(.select)
            }
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(alert.buttons["Close Player"].firstMatch.exists)
            remote.press(.select)
            XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
            let closed = try await receipt()
            XCTAssertFalse(closed.events.contains { $0.item == stock.second.id })
            XCTAssertFalse(closed.catalog.contains { $0.kind == "successor" || $0.kind.hasSuffix("Person") })
            return
        }
        _ = try await fixture("release-original", method: "POST")
        let adopted = try await wait("The authorized successor starts only after an accepted original Stop.") {
            $0.events.contains { $0.event == "start" && matches($0, episode: stock.second) }
        }
        let successor = try XCTUnwrap(adopted.events.last { $0.event == "start" && $0.item == stock.second.id })
        let successorSession = try XCTUnwrap(successor.session)
        let firstStop = try XCTUnwrap(adopted.events.firstIndex {
            $0.event == "stop" && matches($0, episode: stock.first, session: firstSession) && $0.status == 204
        })
        let firstSuccessorEvent = try XCTUnwrap(adopted.events.firstIndex { $0.item == stock.second.id })
        XCTAssertLessThan(firstStop, firstSuccessorEvent)
        XCTAssertNotEqual(firstSession, successorSession)
        XCTAssertEqual(successor.ticks, stock.second.opening)
        XCTAssertEqual(successor.method, "DirectPlay")
        XCTAssertTrue(close.exists)

        if mode == "stale" {
            _ = try await wait("The exact adopted episode's People read is held.") {
                $0.catalog.contains { $0.kind == "successor" && $0.authorized && $0.afterOriginalStop && $0.status == 0 }
            }
            for _ in 0..<3 where close.exists { remote.press(.menu) }
            XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
            _ = try await wait("Close requests the adopted exact episode's Stop before releasing its held metadata.") {
                $0.heldStops.contains { $0.episode == "second" && $0.session == successorSession }
            }
            _ = try await fixture("release-successor", method: "POST")
            _ = try await wait("Explicit Close accepts the successor's exact Stop.") {
                $0.events.contains { $0.event == "stop" && matches($0, episode: stock.second, session: successorSession) && $0.status == 204 }
            }
            _ = try await fixture("release-title", method: "POST")
            _ = try await wait("The sandbox releases a late exact successor People failure.") {
                $0.catalog.contains { $0.kind == "successor" && $0.status == 503 }
            }
            try await Task.sleep(for: .milliseconds(750))
            let stale = try await receipt()
            XCTAssertFalse(stale.catalog.contains { $0.kind.hasSuffix("Person") || ($0.kind == "season" && $0.afterOriginalStop) })
            XCTAssertEqual(stale.events.filter { $0.event == "start" }.count, 2)
            XCTAssertEqual(stale.events.filter { $0.event == "stop" && $0.status == 204 }.count, 2)
            return
        }

        func successorProgress(_ event: Event) -> Bool {
            event.event == "progress" && matches(event, episode: stock.second, session: successorSession)
        }
        let moving = try await wait("The successor is moving before the native Cast test.") {
            $0.events.contains { successorProgress($0) && $0.paused == false && ($0.ticks ?? 0) >= stock.second.opening }
        }
        remote.press(.playPause)
        let paused = try await wait("Pause the exact successor before browsing.") {
            $0.events.dropFirst(moving.events.count).contains { successorProgress($0) && $0.paused == true }
        }
        let anchor = try XCTUnwrap(paused.events.last { successorProgress($0) && $0.paused == true }?.ticks)
        XCTAssertGreaterThanOrEqual(anchor, stock.second.opening)

        let guest = app.buttons["playback.cast.person.\(stock.second.actor)"].firstMatch
        let parent = app.buttons["playback.cast.person.\(stock.parent)"].firstMatch
        let crew = app.buttons["playback.cast.person.\(stock.second.crew)"].firstMatch
        func openCast() {
            let tabs = app.collectionViews["AVInfoMenuCollection"].cells
            let speed = app.cells["Playback Speed"].firstMatch
            if !speed.exists { remote.press(.up) }
            XCTAssertTrue(speed.waitForExistence(timeout: 8), app.debugDescription)
            for direction in [XCUIRemote.Button.down, .down, .up, .down, .up]
                where !parent.exists && !tabs.allElementsBoundByIndex.contains(where: focus) {
                remote.press(direction)
            }
            let target = tabs.containing(.staticText, identifier: "Cast & Crew").firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<6 where !parent.exists && !focus(target) {
                guard let active = tabs.allElementsBoundByIndex.first(where: focus) else { break }
                remote.press(active.frame.midX < target.frame.midX ? .right : .left)
            }
            if !parent.exists && focus(target) { remote.press(.select) }
            XCTAssertTrue(parent.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(guest.waitForExistence(timeout: 8), "The active successor must show its own exact episode actor.")
            XCTAssertTrue(guest.label.contains("New Engineer (Guest Star)"))
            XCTAssertTrue(crew.exists && crew.label.contains("Episode Director"))
            XCTAssertTrue(parent.label.contains("Season Captain"))
            XCTAssertFalse(app.buttons["playback.cast.person.\(stock.first.actor)"].exists)
            XCTAssertFalse(app.buttons["playback.cast.person.\(stock.first.crew)"].exists)
        }
        openCast()
        for direction in [XCUIRemote.Button.down, .right, .down, .right] where !focus(parent) { remote.press(direction) }
        XCTAssertTrue(focus(parent), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(guest.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
        let dismissed = try await receipt()
        XCTAssertEqual(dismissed.events.last(where: successorProgress)?.ticks, anchor)
        XCTAssertFalse(dismissed.catalog.contains { $0.kind.hasSuffix("Person") })
        XCTAssertEqual(dismissed.events.filter { $0.event == "stop" }.count, 1)
        remote.press(.playPause)
        let resumed = try await wait("The first Play/Pause after Cast Back resumes the exact successor.") {
            $0.events.dropFirst(dismissed.events.count).contains { successorProgress($0) && $0.paused == false && ($0.ticks ?? 0) >= anchor }
        }
        remote.press(.playPause)
        _ = try await wait("Repeated Play/Pause pauses the same successor.") {
            $0.events.dropFirst(resumed.events.count).contains { successorProgress($0) && $0.paused == true }
        }
        openCast()
        select(guest, moving: [.down, .left, .down, .left])
        let waiting = try await wait("Selecting the successor's Person holds its own exact Stop.") {
            $0.heldStops.contains { $0.episode == "second" && $0.session == successorSession }
        }
        XCTAssertFalse(waiting.catalog.contains { $0.kind.hasSuffix("Person") })
        XCTAssertEqual(waiting.events.filter { $0.event == "stop" }.count, 1)
        _ = try await fixture("release-successor", method: "POST")
        let finished = try await wait("Only the selected authorized Person is read after successor Stop.") {
            $0.catalog.contains { $0.kind == "successorPerson" }
        }
        XCTAssertTrue(app.staticTexts["Queued Cast Successor Actor"].firstMatch.waitForExistence(timeout: 8))
        let personReads = finished.catalog.filter { $0.kind.hasSuffix("Person") }
        XCTAssertEqual(personReads.map(\.kind), ["successorPerson"])
        XCTAssertTrue(personReads.allSatisfy { $0.status == 200 && $0.authorized && $0.afterOriginalStop && $0.afterSuccessorStop })
        XCTAssertEqual(finished.events.filter { $0.event == "start" }.count, 2)
        XCTAssertEqual(finished.events.filter { $0.event == "stop" }.map(\.status), [204, 204])
        XCTAssertEqual(finished.catalog.filter { $0.kind == "season" && $0.afterOriginalStop }.count, 1)
        let successorDetails = finished.catalog.filter { $0.kind == "successor" }
        XCTAssertEqual(successorDetails.map(\.status), [200])
        XCTAssertEqual(successorDetails.map(\.afterOriginalStop), [mode != "manual"])
        XCTAssertTrue(finished.catalog.allSatisfy(\.authorized))
    }

    @MainActor
    func testStockAppleTVChoosesCurrentJellyfinHLSServerAudio() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let library = environment["MOONFIN_BROWSE_SEARCH_OWNED"],
              let item = environment["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = environment["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let edition = environment["MOONFIN_TV_PLAYBACK_INFO_CUT"],
              let mode = environment["MOONFIN_TV_STANDALONE_STEPS"], mode.hasPrefix("hls-audio-") else {
            throw XCTSkip("Run against the disposable stock Jellyfin Apple TV HLS audio fixture.")
        }
        continueAfterFailure = false
        let usesEpisode = mode.hasPrefix("hls-audio-episode-")
        let activeSRT = ["hls-audio-srt-", "hls-audio-episode-srt-", "hls-audio-episode-next-srt-",
                         "hls-audio-episode-picker-srt-"].contains { mode.hasPrefix($0) }
        let activePGS = ["hls-audio-pgs-", "hls-audio-episode-pgs-", "hls-audio-episode-next-pgs-",
                         "hls-audio-episode-picker-pgs-"].contains { mode.hasPrefix($0) }
        let creditsAutoplay = environment["MOONFIN_TV_HLS_CREDITS_AUTOPLAY"] == "1"
        let usesNextEpisode = mode.hasPrefix("hls-audio-episode-next-")
        let usesEpisodePicker = mode.hasPrefix("hls-audio-episode-picker-")
        let usesSuccessor = usesNextEpisode || usesEpisodePicker
        let closesHeldPick = usesEpisodePicker && mode.hasSuffix("-close-held")
        let refusesSuccessorRelease = usesSuccessor && mode.hasSuffix("-release-refused")
        let refusesSuccessorStop = usesSuccessor && mode.hasSuffix("-refused") && !refusesSuccessorRelease
        let hasAmbiguousNextAudio = usesSuccessor && mode.hasSuffix("-ambiguous")
        let refusesStop = !usesSuccessor && mode.hasSuffix("-refused")
        let rejectsMismatchedCaption = mode.hasSuffix("-mismatched-caption")
        struct Receipt: Decodable {
            struct Signal: Decodable {
                let session: String
                let source: String
                let frequency: Int
                let authorized: Bool
            }
            struct Playlist: Decodable {
                let session: String
                let source: String?
                let audioGroups: Int
                let audioIndex: String?
                let subtitleIndex: String?
            }
            struct Caption: Decodable {
                let index: Int
                let text: String
            }
            struct Bitmap: Decodable {
                let index: Int
                let name: String
                let decoyName: String
            }
            struct Episode: Decodable {
                struct Successor: Decodable {
                    let item: String
                    let title: String
                    let source: String
                    let audioIndex: Int?
                    let bitmapIndex: Int?
                    let sidecar: Caption?
                    let startTicks: Int64
                    let originalEnd: Int64
                }
                let next: Successor?
                let title: String
                let series: String
                let season: String
                let sibling: String
                let decoy: String
                let startTicks: Int64
                let creditsStart: Int64?
                let creditsEnd: Int64?
            }
            let caption: Caption?
            let bitmap: Bitmap?
            let episode: Episode?
            let mismatchedCaptions: Int
            let events: [Event]
            let signals: [Signal]
            let playlists: [Playlist]
            let audioIndices: [Int]
            let viewerConfigurationWrites: Int
        }
        func receipt(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/\(action)"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if action.hasPrefix("release") { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func wait(_ message: String, timeout: Duration = .seconds(20),
                  for condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            var state = try await receipt()
            while !condition(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(170))
                state = try await receipt()
            }
            XCTAssertTrue(condition(state), message)
            return state
        }
        func signal(_ frequency: Int, in state: Receipt, session: String, edition: String? = nil) -> Bool {
            state.signals.contains {
                $0.authorized && $0.session == session && $0.source == (edition ?? source) && abs($0.frequency - frequency) <= 35
            }
        }

        let episode: Receipt.Episode?
        if usesEpisode {
            let state = try await receipt()
            episode = try XCTUnwrap(state.episode)
        } else {
            episode = nil
        }
        let opening = episode?.startTicks ?? 40_000_000
        let earlyCredits = episode?.creditsStart != nil
        let creditsTimeout = 15
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "2000000",
                               "-autoplayNextEpisode", creditsAutoplay ? "YES" : "NO", "-playback.nextUpDisplay", "extended",
                               "-playback.nextUpTimeout", creditsAutoplay ? String(creditsTimeout * 1_000) : "0"]
        if usesSuccessor { app.launchArguments += ["-replace_skip_outro_with_next_up", earlyCredits ? "YES" : "NO"] }
        if earlyCredits {
            app.launchArguments += ["-playback.mediaSegmentCountdown", "both", "-siloMediaSegmentActions", "intro:askToSkip,outro:askToSkip"]
        }
        app.launch()
        defer { app.terminate() }
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func select(_ control: XCUIElement, _ directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(control, in: app, remote: remote, moving: directions)
        }
        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus || control.otherElements.firstMatch.exists && control.otherElements.firstMatch.hasFocus)
        }
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        let libraryCard = element("catalog.library.\(library)")
        if !libraryCard.waitForExistence(timeout: 2) { remote.press(.select) }
        select(libraryCard, [.down, .down, .right, .down, .right])
        if let episode {
            let down = Array(repeating: XCUIRemote.Button.down, count: 8)
            for id in [episode.series, episode.season, item] {
                select(element("catalog.item.\(id)"), down)
            }
            XCTAssertTrue(app.staticTexts[episode.title].firstMatch.exists, app.debugDescription)
        } else {
            select(element("catalog.item.\(item)"), [.down, .right, .down, .down])
        }
        let version = app.buttons["detail.version"].firstMatch
        select(version, Array(repeating: .down, count: 7))
        let cut = app.buttons[edition].firstMatch
        select(cut, Array(repeating: .down, count: 6))
        XCTAssertTrue(cut.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(version.value as? String, edition)
        let subtitles = app.buttons["detail.subtitles"].firstMatch
        select(subtitles, [.down, .down, .down, .right, .down, .right])
        let detailsOff = app.buttons["Off"].firstMatch
        select(detailsOff, [.down, .down, .up, .down])
        XCTAssertTrue(detailsOff.waitForNonExistence(timeout: 8))
        XCTAssertEqual(subtitles.value as? String, "Off")
        select(app.buttons["detail.play"].firstMatch, [.up, .up, .up, .left, .left, .left, .up, .left])

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 14), app.debugDescription)
        let started = try await wait("The original authorized edition must play on genuine Jellyfin HLS.") {
            $0.events.contains { $0.event == "start" && $0.item == item && $0.source == source && $0.authorized }
        }
        let first = try XCTUnwrap(started.events.first { $0.event == "start" })
        let original = try XCTUnwrap(first.session)
        XCTAssertEqual(first.status, 204)
        XCTAssertEqual(first.method, "Transcode")
        XCTAssertEqual(first.ticks, opening)
        let playing = try await wait("The actual initial rendition must carry the English test signal.") {
            signal(440, in: $0, session: original)
        }
        XCTAssertEqual(playing.audioIndices.count, 2)
        XCTAssertTrue(playing.playlists.contains { $0.session == original && $0.audioGroups <= 1 })
        XCTAssertTrue(playing.playlists.filter { $0.session == original }.allSatisfy {
            $0.subtitleIndex == "-1" || !usesEpisode && $0.subtitleIndex == nil
        })
        func progress(_ event: Event, in session: String) -> Bool {
            event.event == "progress" && event.item == item && event.source == source
                && event.session == session && event.authorized && event.status == 204
        }
        remote.press(.playPause)
        let paused = try await wait("Native Play/Pause must pause the original HLS session.") {
            $0.events.contains { progress($0, in: original) && $0.paused == true }
        }
        let anchor = try XCTUnwrap(paused.events.last { progress($0, in: original) && $0.paused == true }?.ticks)
        XCTAssertGreaterThanOrEqual(anchor, opening)

        func checkVisibleCaption(_ caption: Receipt.Caption, stage: String) throws {
            let cue = app.staticTexts["playback.subtitleText"].firstMatch
            XCTAssertTrue(cue.wait(for: \.label, toEqual: caption.text, timeout: 8), app.debugDescription)
            let rendered = try measureCaptionGlyphs(cue, screenshot: XCUIScreen.main.screenshot(), in: app)
            XCTAssertGreaterThan(rendered.pixels, 100, "The exact app-rendered SRT glyphs must appear over the same stock picture.")
            print("Exact stock SRT at \(stage) showed \(rendered.pixels) bright glyph pixels.")
        }
        let caption: Receipt.Caption? = activeSRT ? try XCTUnwrap(playing.caption) : nil
        let bitmap: Receipt.Bitmap? = activePGS ? try XCTUnwrap(playing.bitmap) : nil
        let captionIndex = caption?.index ?? bitmap?.index
        func checkActiveCaption(stage: String) async throws {
            if let caption {
                try checkVisibleCaption(caption, stage: stage)
            } else if bitmap != nil {
                try await assertSubtitleBitmap(.yellow, in: app, stage: stage)
            }
        }
        if let captionIndex {
            app.openTVExternalSubtitles(with: remote)
            let primary = activePGS
                ? app.buttons.matching(NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@",
                                                    "playback.captions.primary", "Primary Subtitle")).firstMatch
                : element("playback.captions.primary")
            let down = Array(repeating: XCUIRemote.Button.down, count: 7)
            let up = Array(repeating: XCUIRemote.Button.up, count: 7)
            select(primary, down + up)
            let stockTrack: XCUIElement
            if let bitmap {
                let decoy = app.cells.matching(NSPredicate(format: "label == %@", bitmap.decoyName)).firstMatch
                XCTAssertTrue(decoy.waitForExistence(timeout: 8), app.debugDescription)
                stockTrack = app.cells.matching(NSPredicate(format: "label == %@", bitmap.name)).firstMatch
            } else {
                stockTrack = element("playback.captions.primary.external.\(captionIndex)")
            }
            select(stockTrack, down + up)
            if activePGS {
                _ = try await wait("The player must read the exact authorized embedded SUP before dismissing the subtitle tab.") {
                    $0.events.contains {
                        $0.event == "subtitle" && $0.item == item && $0.source == source && $0.subtitleIndex == captionIndex
                            && $0.status == 200 && $0.authorized
                    }
                }
            }
            if !primary.waitForExistence(timeout: 2) { remote.press(.menu) }
            XCTAssertTrue(primary.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(primary.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
            try await checkActiveCaption(stage: "original pause")
            let selected = try await receipt()
            XCTAssertEqual(selected.events.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex), [captionIndex])
            if activePGS {
                XCTAssertTrue(selected.playlists.contains { $0.session == original && $0.subtitleIndex == "-1" })
            }
            XCTAssertEqual(selected.events.filter { $0.event == "start" }.count, 1)
            XCTAssertEqual(selected.events.last { progress($0, in: original) }?.ticks, anchor)
        }

        let speed = app.cells["Playback Speed"].firstMatch
        let providerAudio = app.cells["Audio Track"].firstMatch
        let nativeAudio = app.cells["AVAudibleSettings"].firstMatch
        let nativeSubtitles = app.cells["AVLegibleSettings"].firstMatch
        func focusTransport(_ target: XCUIElement) {
            if !speed.exists { remote.press(.up) }
            XCTAssertTrue(speed.waitForExistence(timeout: 8), app.debugDescription)
            let controls = [app.cells["Episodes"].firstMatch, app.cells["Playback Options"].firstMatch,
                            app.cells["Chapters"].firstMatch, speed, providerAudio, nativeAudio, nativeSubtitles]
            for direction in [XCUIRemote.Button.up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(direction)
            }
            for _ in 0..<9 where !focused(target) {
                guard let current = controls.first(where: focused) else { break }
                remote.press(current.frame.midX < target.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(target), app.debugDescription)
        }
        func openNativeSubtitleOff() -> XCUIElement {
            focusTransport(nativeSubtitles)
            remote.press(.select)
            let off = app.cells.containing(.staticText, identifier: "Off").firstMatch
            XCTAssertTrue(off.waitForExistence(timeout: 8), app.debugDescription)
            return off
        }

        XCTAssertTrue(close.exists)
        if activePGS {
            XCTAssertTrue(providerAudio.waitForExistence(timeout: 8),
                          "Native Audio Track must expose indexed HLS audio while the exact authorized embedded bitmap is active.")
        } else if usesEpisode {
            XCTAssertTrue(providerAudio.waitForExistence(timeout: 8),
                          "Native Audio Track must expose the exact episode’s indexed audio on single-rendition HLS.")
        } else {
            _ = providerAudio.waitForExistence(timeout: 3)
        }
        let audio = providerAudio.exists ? providerAudio : nativeAudio
        XCTAssertTrue(audio.waitForExistence(timeout: 8), "The native transport must offer the source's indexed audio choices on single-rendition HLS.")
        focusTransport(audio)
        remote.press(.select)
        let signalOption = app.cells.containing(.staticText, identifier: "Japanese Signal").firstMatch
        let japanese = signalOption.waitForExistence(timeout: 2)
            ? signalOption : app.cells.containing(.staticText, identifier: "Japanese").firstMatch
        XCTAssertTrue(japanese.waitForExistence(timeout: 8), "The exact source's Japanese stream must be selectable in the native Audio menu.")
        select(japanese, [.down, .down, .up, .down])
        if !rejectsMismatchedCaption {
            let pending = try await wait("The exact original Stop must reach the stock relay.") {
                $0.events.contains { $0.event == "stopPending" && $0.session == original }
            }
            XCTAssertEqual(pending.events.filter { $0.event == "start" }.count, 1)
            XCTAssertEqual(pending.events.first { $0.event == "stopPending" && $0.session == original }?.ticks, anchor)
            XCTAssertFalse(pending.events.contains { $0.event == "encoderRelease" && $0.session == original })
            if !refusesStop || activePGS { try await checkActiveCaption(stage: "held original Stop") }
            let newIndex = playing.audioIndices[1]
            XCTAssertTrue(pending.events.contains {
                $0.event == "negotiate" && $0.requestedAudioIndex == newIndex && $0.source == source
                    && $0.item == item && $0.authorized && $0.status == 200
            })
        }
        let surviving: String
        if rejectsMismatchedCaption {
            let discarded = try await wait("Discard the candidate with a mismatched caption descriptor.") {
                $0.mismatchedCaptions == 1 && $0.events.contains { $0.event == "encoderRelease" && $0.session != original }
            }
            XCTAssertEqual(discarded.events.filter { $0.event == "start" }.count, 1)
            XCTAssertFalse(discarded.events.contains { $0.event == "stop" || $0.event == "stopPending" })
            let error = app.alerts.firstMatch
            XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(error.waitForNonExistence(timeout: 8))
            try await checkActiveCaption(stage: "discarded mismatched caption")
            surviving = original
        } else if refusesStop {
            let refused = try await wait("Stock playback must handle the exact original Stop refusal.") {
                $0.events.contains { $0.event == "stop" && $0.session == original && $0.status == 409 }
            }
            let error = app.alerts.firstMatch
            XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(refused.events.filter { $0.event == "start" }.count, 1)
            if usesEpisode || activePGS {
                XCTAssertTrue(signal(440, in: refused, session: original))
                XCTAssertEqual(refused.events.last { $0.event == "stop" && $0.session == original }?.ticks, anchor)
            }
            XCTAssertFalse(refused.events.contains { $0.event == "encoderRelease" && $0.session == original })
            remote.press(.select)
            XCTAssertTrue(error.waitForNonExistence(timeout: 8))
            XCTAssertTrue(close.exists)
            try await checkActiveCaption(stage: "refused Stop")
            surviving = original
        } else {
            _ = try await receipt("release")
            let changed = try await wait("The replacement must report its authorized Japanese HLS source.") {
                $0.events.filter { $0.event == "start" }.count == 2
            }
            let replacement = try XCTUnwrap(changed.events.last { $0.event == "start" })
            surviving = try XCTUnwrap(replacement.session)
            XCTAssertNotEqual(surviving, original)
            XCTAssertEqual(replacement.source, source)
            XCTAssertEqual(replacement.item, item)
            XCTAssertEqual(replacement.status, 204)
            XCTAssertTrue(replacement.authorized)
            XCTAssertEqual(replacement.method, "Transcode")
            XCTAssertEqual(replacement.paused, true)
            XCTAssertEqual(Double(try XCTUnwrap(replacement.ticks)), Double(anchor), accuracy: 2_500_000)
            let stop = try XCTUnwrap(changed.events.firstIndex {
                $0.event == "stop" && $0.session == original && $0.status == 204
            })
            let encoder = try XCTUnwrap(changed.events.firstIndex {
                $0.event == "encoderRelease" && $0.session == original && $0.status == 204
            })
            let start = try XCTUnwrap(changed.events.firstIndex { $0.event == "start" && $0.session == surviving })
            XCTAssertLessThan(stop, encoder)
            XCTAssertLessThan(encoder, start)
            let delivered = try await wait("The actual replacement rendition must carry the Japanese test signal.") {
                signal(880, in: $0, session: surviving)
            }
            XCTAssertFalse(signal(440, in: delivered, session: surviving))
            try await checkActiveCaption(stage: "new paused rendition")
            XCTAssertTrue(delivered.playlists.filter { $0.session == surviving }.allSatisfy { $0.subtitleIndex == "-1" })
            XCTAssertTrue(japanese.waitForNonExistence(timeout: 8), "The native Audio Track popup must close after a deliberate selection.")
            remote.press(.playPause)
            let resumed = try await wait("Native Play/Pause resumes the actual Japanese rendition on the same source clock.") {
                $0.events.dropFirst(delivered.events.count).contains { progress($0, in: surviving) && $0.paused == false }
            }
            let moving = try XCTUnwrap(resumed.events.last { progress($0, in: surviving) && $0.paused == false })
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(moving.ticks), anchor - 1_000_000)
            try await Task.sleep(for: .milliseconds(650))
            remote.press(.playPause)
            let held = try await wait("Repeated native Play/Pause pauses the same Japanese rendition after it advances.") {
                $0.events.dropFirst(resumed.events.count).contains { progress($0, in: surviving) && $0.paused == true }
            }
            XCTAssertGreaterThan(try XCTUnwrap(held.events.last { progress($0, in: surviving) }?.ticks),
                                 try XCTUnwrap(moving.ticks))
            if captionIndex != nil {
                try await checkActiveCaption(stage: "new rendition after Play/Pause")
                if activePGS && !usesSuccessor {
                    try await Task.sleep(for: .milliseconds(650))
                    remote.press(.playPause)
                    _ = try await wait("The adopted rendition must cross the later EDL cut on its original source clock.",
                                       timeout: .seconds(26)) {
                        $0.events.dropFirst(held.events.count).contains {
                            progress($0, in: surviving) && $0.paused == false && ($0.ticks ?? 0) >= 160_000_000
                        }
                    }
                    try await assertSubtitleBitmap(.green, in: app, stage: "adopted rendition after the later EDL cut")
                }
            } else if !usesSuccessor && nativeSubtitles.exists {
                let restoredOff = openNativeSubtitleOff()
                XCTAssertTrue(restoredOff.isSelected || restoredOff.images["checkmark"].exists,
                              "The actual replacement must retain native Subtitles Off.")
                remote.press(.menu)
            }
        }
        if usesSuccessor {
            let next = try XCTUnwrap(episode?.next)
            let nextBitmap = activePGS ? try XCTUnwrap(next.bitmapIndex) : nil
            let nextSidecar = activeSRT ? try XCTUnwrap(next.sidecar) : nil
            if let nextBitmap { XCTAssertNotEqual(nextBitmap, bitmap?.index) }
            func successorTraffic(_ event: Event) -> Bool {
                event.item == next.item || event.source == next.source
            }
            let beforeActivation = try await receipt()
            let pausedOriginal = beforeActivation.events.last { progress($0, in: surviving) && $0.paused == true }
            if usesEpisodePicker {
                let episodes = app.cells["Episodes"].firstMatch
                let current = element("playback.episodes.item.\(item)")
                let successor = element("playback.episodes.item.\(next.item)")
                focusTransport(episodes)
                remote.press(.select)
                XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(successor.exists, app.debugDescription)
                remote.press(.menu)
                XCTAssertTrue(current.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
                let cancelled = try await receipt()
                XCTAssertFalse(cancelled.events.dropFirst(beforeActivation.events.count).contains {
                    $0.event == "stop" || $0.event == "stopPending" || $0.event == "encoderRelease" || $0.item == next.item
                }, "Back from Episodes keeps the same paused original session and performs no successor read.")
                XCTAssertEqual(cancelled.events.last { progress($0, in: surviving) }?.ticks, pausedOriginal?.ticks)
                try await checkActiveCaption(stage: "after dismissing Episodes")
                focusTransport(episodes)
                remote.press(.select)
                XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
                select(successor, [.down, .down, .up, .down])
            } else {
                remote.press(.playPause)
                _ = try await wait("Native Play must continue the selected Japanese rendition to its natural end.") {
                    $0.events.dropFirst(beforeActivation.events.count).contains { progress($0, in: surviving) && $0.paused == false }
                }
                let playNext = app.buttons["playback.next-up.play"].firstMatch
                if let creditsStart = episode?.creditsStart, let creditsEnd = episode?.creditsEnd {
                    _ = try await wait("The viewer must read the exact original stock Outro.") {
                        $0.events.contains { $0.event == "segments" && $0.item == item && $0.authorized && $0.status == 200 }
                    }
                    XCTAssertTrue(playNext.waitForExistence(timeout: 24), app.debugDescription)
                    XCTAssertFalse(app.buttons["Skip Credits"].firstMatch.exists)
                    let beforePause = try await receipt()
                    remote.press(.playPause)
                    _ = try await wait("Native Pause holds the same Japanese source in its playable Credits.") {
                        $0.events.dropFirst(beforePause.events.count).contains {
                            progress($0, in: surviving) && $0.paused == true && (creditsStart..<creditsEnd).contains($0.ticks ?? -1)
                        }
                    }
                    XCTAssertFalse(beforePause.events.contains { $0.event == "stopPending" && $0.session == surviving })
                    XCTAssertFalse(beforePause.events.contains(where: successorTraffic))
                    if let caption {
                        try checkVisibleCaption(caption, stage: "original Japanese episode paused during Credits")
                    } else {
                        try await assertSubtitleBitmap(.green, in: app, stage: "original Japanese episode paused during Credits")
                    }
                } else {
                    _ = try await wait("The replacement really ends and sends its exact source-clock Stop.", timeout: .seconds(40)) {
                        $0.events.contains { $0.event == "stopPending" && $0.session == surviving }
                    }
                    XCTAssertTrue(playNext.waitForExistence(timeout: 10), app.debugDescription)
                }
                XCTAssertTrue(playNext.label.contains(next.title), playNext.label)
                if creditsAutoplay {
                    let timer = app.staticTexts["playback.next-up.countdown"].firstMatch
                    XCTAssertTrue(timer.waitForExistence(timeout: 3), app.debugDescription)
                    let remaining = try XCTUnwrap(timer.label.split(separator: ":").last.flatMap { Int($0) })
                    XCTAssertTrue((1...creditsTimeout).contains(remaining), timer.label)
                    try await Task.sleep(for: .seconds(remaining) + .milliseconds(700))
                } else {
                    XCTAssertTrue(playNext.hasFocus, app.debugDescription)
                    remote.press(.select)
                }
            }
            let held = try await wait("The exact Japanese session must send Stop before the Episode can open.") {
                $0.events.contains { $0.event == "stopPending" && $0.session == surviving }
            }
            XCTAssertEqual(held.events.last { $0.event == "stopPending" }?.ticks,
                           usesEpisodePicker ? pausedOriginal?.ticks : next.originalEnd)
            let confirmingReads = held.events.filter(successorTraffic)
            XCTAssertEqual(confirmingReads.count, usesEpisodePicker ? 1 : 0)
            XCTAssertTrue(confirmingReads.allSatisfy { $0.event == "metadata" && $0.authorized && $0.status == 200 })
            XCTAssertFalse(held.events.contains { $0.event == "encoderRelease" && $0.session == surviving })
            if closesHeldPick {
                for _ in 0..<3 where close.exists { remote.press(.menu) }
                XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
                let closing = try await receipt()
                XCTAssertFalse(closing.events.contains { $0.event == "stop" && $0.session == surviving })
            }
            _ = try await receipt("release-next")
            if closesHeldPick {
                _ = try await wait("Closing during Stop must release the exact old encoder.") {
                    $0.events.contains { $0.event == "stop" && $0.session == surviving && $0.status == 204 }
                        && $0.events.contains { $0.event == "encoderRelease" && $0.session == surviving && $0.status == 204 }
                }
                try await Task.sleep(for: .milliseconds(800))
                let closed = try await receipt()
                XCTAssertEqual(closed.events.filter { $0.item == next.item || $0.source == next.source }.map(\.event), ["metadata"])
                XCTAssertEqual(closed.events.filter { $0.event == "start" }.compactMap(\.session), [original, surviving])
                XCTAssertEqual(closed.events.filter { $0.event == "stop" }.compactMap(\.session), [original, surviving])
                XCTAssertEqual(closed.events.filter { $0.event == "encoderRelease" }.compactMap(\.session), [original, surviving])
                XCTAssertEqual(closed.viewerConfigurationWrites, 0)
                return
            }
            if (activePGS || activeSRT) && !refusesSuccessorStop && !refusesSuccessorRelease {
                let pending = try await wait("Hold the exact old encoder after accepting its Stop.") {
                    $0.events.contains { $0.event == "encoderPending" && $0.item == item && $0.source == source
                        && $0.session == surviving && $0.authorized }
                }
                XCTAssertTrue(pending.events.contains { $0.event == "stop" && $0.session == surviving && $0.status == 204 })
                XCTAssertFalse(pending.events.contains { $0.event == "encoderRelease" && $0.session == surviving })
                XCTAssertEqual(pending.events.filter(successorTraffic).map(\.event), usesEpisodePicker ? ["metadata"] : [])
                _ = try await receipt("release-next-encoder")
            }
            if refusesSuccessorStop || refusesSuccessorRelease {
                let refusedEvent = refusesSuccessorStop ? "stop" : "encoderRelease"
                _ = try await wait("The relay must refuse the exact transitioning Japanese session’s \(refusedEvent).") {
                    $0.events.contains { $0.event == refusedEvent && $0.session == surviving && $0.status == 409 }
                }
                let retainOriginal = usesEpisodePicker && refusesSuccessorStop
                let error = app.alerts.firstMatch
                XCTAssertTrue(error.waitForExistence(timeout: 10), app.debugDescription)
                let exit = error.buttons[retainOriginal ? "OK" : "Close Player"].firstMatch
                XCTAssertTrue(exit.exists && exit.hasFocus, app.debugDescription)
                remote.press(.select)
                if retainOriginal {
                    XCTAssertTrue(error.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
                    let retained = try await receipt()
                    XCTAssertTrue(signal(880, in: retained, session: surviving))
                    XCTAssertEqual(retained.events.last { progress($0, in: surviving) }?.ticks, pausedOriginal?.ticks)
                    XCTAssertFalse(retained.events.contains { $0.event == "encoderRelease" && $0.session == surviving })
                    for _ in 0..<3 where close.exists { remote.press(.menu) }
                }
                XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
                let refused: Receipt
                if retainOriginal {
                    refused = try await wait("Explicit Close retires the still-active original after refusal.") {
                        $0.events.contains { $0.event == "stop" && $0.session == surviving && $0.status == 204 }
                            && $0.events.contains { $0.event == "encoderRelease" && $0.session == surviving && $0.status == 204 }
                    }
                } else {
                    refused = try await receipt()
                }
                XCTAssertEqual(refused.events.filter { $0.item == next.item || $0.source == next.source }.map(\.event),
                               usesEpisodePicker ? ["metadata"] : [])
                XCTAssertEqual(refused.events.filter { $0.event == "start" }.count, 2)
                if let captionIndex {
                    XCTAssertEqual(refused.events.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex), [captionIndex])
                }
                XCTAssertEqual(refused.events.filter { $0.event == "stop" && $0.session == surviving }.map(\.status),
                               retainOriginal ? [409, 204] : [refusesSuccessorStop ? 409 : 204])
                XCTAssertEqual(refused.events.filter { $0.event == "encoderRelease" && $0.session == surviving }.map(\.status),
                               [refusesSuccessorRelease ? 409 : 204])
                XCTAssertEqual(refused.viewerConfigurationWrites, 0)
                return
            }
            let changed = try await wait("The exact authorized successor must play a stock rendition.") {
                $0.events.contains { $0.event == "start" && $0.item == next.item && $0.source == next.source }
            }
            let opened = try XCTUnwrap(changed.events.first { $0.event == "start" && $0.item == next.item })
            let nextSession = try XCTUnwrap(opened.session)
            XCTAssertNotEqual(nextSession, surviving)
            XCTAssertTrue(opened.authorized)
            XCTAssertEqual(opened.method, "Transcode")
            XCTAssertEqual(opened.ticks, next.startTicks)
            let stop = try XCTUnwrap(changed.events.firstIndex {
                $0.event == "stop" && $0.session == surviving && $0.status == 204 && $0.authorized
            })
            let release = try XCTUnwrap(changed.events.firstIndex {
                $0.event == "encoderRelease" && $0.session == surviving && $0.status == 204
            })
            let firstNext = try XCTUnwrap(changed.events.firstIndex {
                $0.item == next.item && (!usesEpisodePicker || $0.event != "metadata")
            })
            XCTAssertLessThan(stop, release)
            XCTAssertLessThan(release, firstNext)
            XCTAssertTrue(changed.events.contains { $0.event == "metadata" && $0.item == next.item
                && $0.authorized && $0.status == 200 })
            let sampled = try await wait("Decode actual audio from the exact next Episode rendition.") {
                $0.signals.contains { $0.session == nextSession && $0.source == next.source && $0.authorized }
            }
            let nextSignals = sampled.signals.filter { $0.session == nextSession }.map(\.frequency)
            XCTAssertTrue(signal(hasAmbiguousNextAudio ? 520 : 960, in: sampled, session: nextSession, edition: next.source),
                          "Use the uniquely matched Japanese identity, or the server default for an ambiguous match. Decoded Hz: \(nextSignals)")
            XCTAssertTrue(sampled.events.contains { $0.event == "negotiate" && $0.item == next.item && $0.source == next.source
                && $0.requestedAudioIndex == next.audioIndex && $0.authorized && $0.status == 200 })
            XCTAssertTrue(sampled.playlists.contains { $0.session == nextSession && $0.subtitleIndex == "-1" })
            if let nextBitmap {
                XCTAssertTrue(sampled.events.contains { $0.event == "subtitle" && $0.subtitleIndex == nextBitmap
                    && $0.item == next.item && $0.source == next.source && $0.status == 200 && $0.authorized })
                try await assertSubtitleBitmap(.green, in: app, stage: "exact successor original EDL start")
            } else if let nextSidecar {
                XCTAssertTrue(sampled.events.contains { $0.event == "subtitle" && $0.subtitleIndex == nextSidecar.index
                    && $0.item == next.item && $0.source == next.source && $0.status == 200 && $0.authorized })
                try checkVisibleCaption(nextSidecar, stage: "exact successor original EDL start")
            } else {
                XCTAssertFalse(sampled.events.contains { $0.event == "subtitle" })
            }
            XCTAssertFalse(sampled.events.contains { $0.source == episode?.decoy })

            let movingNext = try await wait("The successor must play past its original EDL start before testing native controls.") {
                $0.events.contains { $0.event == "progress" && $0.session == nextSession && $0.paused == false
                    && $0.authorized && ($0.ticks ?? 0) > next.startTicks }
            }
            remote.press(.playPause)
            let pausedNext = try await wait("One native Play/Pause pauses the successor on its original source clock.") {
                $0.events.dropFirst(movingNext.events.count).contains {
                    $0.event == "progress" && $0.session == nextSession && $0.paused == true
                        && $0.authorized && ($0.ticks ?? 0) >= next.startTicks
                }
            }
            if let nextSidecar { try checkVisibleCaption(nextSidecar, stage: "paused successor") }
            try await Task.sleep(for: .milliseconds(650))
            remote.press(.playPause)
            _ = try await wait("One further Play/Pause resumes the same authorized successor.") {
                $0.events.dropFirst(pausedNext.events.count).contains {
                    $0.event == "progress" && $0.session == nextSession && $0.paused == false && $0.authorized
                }
            }
            for _ in 0..<3 where close.exists { remote.press(.menu) }
            XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
            let finished = try await wait("Final Close retires the successor and only its own encoder.") {
                $0.events.contains { $0.event == "stop" && $0.session == nextSession && $0.status == 204
                    && $0.authorized && $0.item == next.item && $0.source == next.source }
                && $0.events.contains { $0.event == "encoderRelease" && $0.session == nextSession && $0.status == 204 }
            }
            XCTAssertEqual(finished.events.filter { $0.event == "start" }.compactMap(\.session), [original, surviving, nextSession])
            XCTAssertEqual(finished.events.filter { $0.event == "stop" }.compactMap(\.session), [original, surviving, nextSession])
            XCTAssertEqual(finished.events.filter { $0.event == "encoderRelease" }.compactMap(\.session), [original, surviving, nextSession])
            if let captionIndex, let nextIndex = nextBitmap ?? nextSidecar?.index {
                let reads = finished.events.filter { $0.event == "subtitle" }
                XCTAssertEqual(reads.compactMap(\.subtitleIndex), [captionIndex, nextIndex])
                XCTAssertEqual(reads.map(\.item), [item, next.item])
                XCTAssertEqual(reads.compactMap(\.source), [source, next.source])
                XCTAssertTrue(reads.allSatisfy { $0.status == 200 && $0.authorized })
            }
            let pausedTicks = try XCTUnwrap(pausedNext.events.last { $0.event == "progress" && $0.session == nextSession }?.ticks)
            let closedTicks = try XCTUnwrap(finished.events.last { $0.event == "stop" && $0.session == nextSession }?.ticks)
            XCTAssertGreaterThan(closedTicks, pausedTicks, "The successor picture and original media clock advance after native Play.")
            XCTAssertEqual(finished.viewerConfigurationWrites, 0)
            return
        }

        let beforeClose = try await receipt()
        XCTAssertTrue(close.exists)
        for _ in 0..<3 where close.exists { remote.press(.menu) }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        let finished = try await wait("Close must accept exactly one final Stop on the retained edition.") {
            $0.events.dropFirst(beforeClose.events.count).contains {
                $0.event == "stop" && $0.session == surviving && $0.source == source && $0.item == item
                    && $0.authorized && $0.status == 204
            }
        }
        XCTAssertEqual(finished.events.filter { $0.event == "stop" && $0.session == surviving && $0.status == 204 }.count, 1)
        if activePGS || (usesEpisode && activeSRT) {
            let closed = try await wait("Release exactly the active encoder after the retained subtitle and final Stop.") {
                $0.events.contains { $0.event == "encoderRelease" && $0.session == surviving && $0.status == 204 }
            }
            XCTAssertEqual(closed.events.filter { $0.event == "encoderRelease" && $0.session == surviving }.map(\.status), [204])
            XCTAssertTrue(closed.events.filter { $0.event == "negotiate" }.allSatisfy { $0.requestedSubtitleIndex == -1 })
        }
        XCTAssertEqual(finished.events.filter { $0.event == "start" }.count, refusesStop || rejectsMismatchedCaption ? 1 : 2)
        if let captionIndex {
            let reads = finished.events.filter { $0.event == "subtitle" }
            func compact(_ value: String?) -> String? { value?.replacingOccurrences(of: "-", with: "").lowercased() }
            XCTAssertEqual(reads.count, 1, "Retain the one verified exact active cue without reading another source or track.")
            XCTAssertTrue(reads.allSatisfy {
                $0.authorized && $0.status == 200 && compact($0.item) == compact(item)
                    && compact($0.source) == compact(source) && $0.subtitleIndex == captionIndex
            })
        }
        XCTAssertEqual(finished.viewerConfigurationWrites, 0)
        XCTAssertEqual(finished.events.filter { $0.event == "negotiate" }.count, 2)
        XCTAssertTrue(finished.playlists.allSatisfy { $0.source == source })
        if let episode {
            if captionIndex == nil { XCTAssertFalse(finished.events.contains { $0.event == "subtitle" }) }
            XCTAssertTrue(app.staticTexts[episode.title].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            func normalized(_ value: String?) -> String? { value?.replacingOccurrences(of: "-", with: "").lowercased() }
            XCTAssertFalse(finished.events.contains { normalized($0.item) == normalized(episode.sibling)
                || normalized($0.source) == normalized(episode.decoy) })
            XCTAssertTrue(finished.events.filter { ["start", "stop", "hls", "negotiate"].contains($0.event) }
                .allSatisfy { $0.authorized && normalized($0.item) == normalized(item) })
        }
    }

    @MainActor
    private func assertReadableChapterPreview(_ card: XCUIElement, color channel: Int, title: String, in app: XCUIApplication) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            let sx = CGFloat(image.width) / app.frame.width
            let sy = CGFloat(image.height) / app.frame.height
            let frame = card.frame.offsetBy(dx: -app.frame.minX, dy: -app.frame.minY)
            let framePixels = CGRect(x: frame.minX * sx, y: frame.minY * sy, width: frame.width * sx, height: frame.height * sy)
            let crop = framePixels.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            if let region = image.cropping(to: crop) {
                var pixels = [UInt8](repeating: 0, count: region.width * region.height * 4)
                let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
                    guard let context = CGContext(data: buffer.baseAddress, width: region.width, height: region.height,
                                                  bitsPerComponent: 8, bytesPerRow: region.width * 4,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                    context.draw(region, in: CGRect(x: 0, y: 0, width: region.width, height: region.height))
                    return true
                }
                XCTAssertTrue(drawn)
                var pixelCount = 0
                var left = region.width, right = 0, top = region.height, bottom = 0
                for y in 0..<region.height {
                    for x in 0..<region.width {
                        let offset = (y * region.width + x) * 4
                        let color = Int(pixels[offset + channel])
                        if color > 145 && (0...2).allSatisfy({ $0 == channel || color > Int(pixels[offset + $0]) + 65 }) {
                            pixelCount += 1
                            left = min(left, x)
                            right = max(right, x)
                            top = min(top, y)
                            bottom = max(bottom, y)
                        }
                    }
                }
                if right - left >= 160, bottom - top >= 80, pixelCount > 9_000 {
                    print("Stock chapter preview \(title) rendered \(right - left + 1)×\(bottom - top + 1) pixels with \(pixelCount) authored-color pixels.")
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(350))
        }
        XCTFail("The tagged \(title) artwork must occupy a readable 160×80 pixels in its own visible card.")
    }

    @MainActor
    func testStockJellyfinAppleTVAlternateMovieAACDirectPlaysAndResetsForPrimary() async throws {
        try await verifyStockJellyfinAppleTVAlternateMovieAAC(incompatible: false)
    }

    @MainActor
    func testStockJellyfinAppleTVAlternateMovieAACRetiresIncompatibleProbe() async throws {
        try await verifyStockJellyfinAppleTVAlternateMovieAAC(incompatible: true)
    }

    @MainActor
    func testStockJellyfinAppleTVAlternateAACWithOffDirectPlays() async throws {
        try await verifyStockJellyfinAppleTVAlternateMovieAAC(incompatible: false, intent: .off)
    }

    @MainActor
    func testStockJellyfinAppleTVAlternateAACWithEmbeddedDirectPlays() async throws {
        try await verifyStockJellyfinAppleTVAlternateMovieAAC(incompatible: false, intent: .embedded)
    }

    @MainActor
    func testStockJellyfinAppleTVAlternateAACWithSubRipDirectPlays() async throws {
        try await verifyStockJellyfinAppleTVAlternateMovieAAC(incompatible: false, intent: .subrip)
    }

    @MainActor
    func testStockJellyfinAppleTVAlternateAACWithSubRipUsesExactFallback() async throws {
        try await verifyStockJellyfinAppleTVAlternateMovieAAC(incompatible: true, intent: .subrip)
    }

    @MainActor
    private func verifyStockJellyfinAppleTVAlternateMovieAAC(incompatible: Bool, intent: AlternateAACCaptionIntent? = nil) async throws {
        struct Stock: Decodable {
            struct Edition: Decodable {
                let edition: String
                let source: String
                let audio: Int
                let audioName: String
                let startTicks: Int64
                let embeddedIndex: Int?
                let embeddedName: String?
                let embeddedCue: String?
                let sidecarIndex: Int?
                let sidecarName: String?
                let sidecarCue: String?
                let captionDecoys: [String]?
            }
            let root: String
            let library: String
            let editions: [Edition]
        }
        struct Receipt: Decodable { let events: [Event] }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"],
              let data = env["MOONFIN_TV_ALTERNATE_AAC"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the exact Apple TV stock Jellyfin alternate-edition fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: data)
        continueAfterFailure = false
        XCTAssertEqual(stock.editions.count, 3)
        XCTAssertEqual(stock.editions[0].source, stock.root)
        let selected = stock.editions[incompatible ? 2 : 1]
        XCTAssertNotEqual(selected.source, stock.root)

        func events() async throws -> [Event] {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func select(_ item: XCUIElement, moving moves: [XCUIRemote.Button]) {
            selectCaptionPaneControl(item, in: app, remote: remote, moving: moves)
        }
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        let library = element("catalog.library.\(stock.library)")
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        select(library, moving: [.down, .down, .right, .down, .right])
        select(element("catalog.item.\(stock.root)"), moving: [.down, .right, .down, .down])

        let version = app.buttons["detail.version"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        let captions = app.buttons["detail.subtitles"].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        let close = app.playerCloseControl
        let down = Array(repeating: XCUIRemote.Button.down, count: 8)
        func chooseEdition(_ edition: String) {
            select(version, moving: down)
            let choice = app.buttons[edition].firstMatch
            select(choice, moving: down)
            XCTAssertTrue(choice.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(version.value as? String, edition)
        }

        func verifyNativeAudio(_ language: String) {
            let controls = ["Playback Options", "Playback Timeline", "Playback Speed", "AVAudibleSettings",
                            "AVLegibleSettings", "Playback Info", "Quality"].map { app.cells[$0].firstMatch }
            let audible = app.cells["AVAudibleSettings"].firstMatch
            for direction in [XCUIRemote.Button.up, .up, .down, .up] where !controls.contains(where: { $0.exists && $0.hasFocus }) {
                remote.press(direction)
            }
            XCTAssertTrue(audible.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<8 where !audible.hasFocus {
                guard let current = controls.first(where: { $0.exists && $0.hasFocus }) else { break }
                remote.press(current.frame.midX < audible.frame.midX ? .right : .left)
            }
            XCTAssertTrue(audible.hasFocus, app.debugDescription)
            remote.press(.select)
            let languages = app.cells.matching(identifier: "AVLanguagesMenu")
            let rows = app.cells.matching(NSPredicate(format: "label CONTAINS[c] %@", language))
            if !rows.firstMatch.waitForExistence(timeout: 2), languages.firstMatch.exists {
                for _ in 0..<5 where !languages.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(.down) }
                XCTAssertTrue(languages.allElementsBoundByIndex.contains(where: \.hasFocus))
                remote.press(.select)
            }
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(rows.allElementsBoundByIndex.contains { $0.isSelected || $0.label.hasPrefix("selected") },
                          "The exact edition should use \(language) audio.")
            let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            photo.name = "Exact Jellyfin edition in Direct Play with native \(language) audio"
            photo.lifetime = .keepAlways
            add(photo)
            for _ in 0..<2 where rows.firstMatch.exists || languages.firstMatch.exists { remote.press(.menu) }
            XCTAssertTrue(rows.firstMatch.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
        }

        func playEdition(_ edition: Stock.Edition, chooseAudio: Bool, usesFallback: Bool, captionIntent: AlternateAACCaptionIntent? = nil) async throws {
            let before = try await events().count
            func reports() async throws -> [Event] { Array(try await events().dropFirst(before)) }
            func wait(_ message: String, accepting predicate: ([Event]) -> Bool) async throws -> [Event] {
                let deadline = ContinuousClock.now + .seconds(22)
                var seen = try await reports()
                while !predicate(seen), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(160))
                    seen = try await reports()
                }
                XCTAssertTrue(predicate(seen), message)
                return seen
            }
            let caption: (name: String, index: Int, cue: String?)?
            switch captionIntent {
            case .off:
                caption = ("Off", -1, nil)
            case .embedded:
                caption = (try XCTUnwrap(edition.embeddedName), try XCTUnwrap(edition.embeddedIndex),
                           try XCTUnwrap(edition.embeddedCue))
            case .subrip:
                caption = (try XCTUnwrap(edition.sidecarName), try XCTUnwrap(edition.sidecarIndex),
                           try XCTUnwrap(edition.sidecarCue))
            case nil:
                caption = nil
            }
            XCTAssertEqual(audio.value as? String, "Automatic")
            XCTAssertEqual(captions.value as? String, "Automatic")
            if chooseAudio {
                select(audio, moving: [.down, .down, .right, .right, .down, .right, .down])
                let choice = app.buttons[edition.audioName].firstMatch
                select(choice, moving: down)
                XCTAssertTrue(choice.waitForNonExistence(timeout: 8))
                XCTAssertEqual(audio.value as? String, edition.audioName)
                XCTAssertEqual(captions.value as? String, "Automatic")
            }
            if let caption {
                select(captions, moving: [.right, .down, .right, .down, .right])
                let choice = app.buttons[caption.name].firstMatch
                select(choice, moving: down)
                XCTAssertTrue(choice.waitForNonExistence(timeout: 8))
                XCTAssertEqual(captions.value as? String, caption.name)
                XCTAssertEqual(audio.value as? String, edition.audioName)
            }
            let pending = try await reports()
            XCTAssertTrue(pending.isEmpty)
            select(play, moving: [.up, .up, .up, .left, .left, .left, .up, .left])
            XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)

            let opened = try await wait("The chosen root and edition must start on the original EDL clock.") {
                $0.contains { $0.event == "start" && $0.item == stock.root && $0.source == edition.source }
            }
            let start = try XCTUnwrap(opened.first { $0.event == "start" })
            let session = try XCTUnwrap(start.session)
            XCTAssertTrue(start.authorized)
            XCTAssertEqual(start.status, 204)
            XCTAssertEqual(start.ticks, edition.startTicks)
            XCTAssertEqual(start.method, usesFallback ? "Transcode" : "DirectPlay")
            let approvals = opened.filter { $0.event == "editionApproval" }
            XCTAssertEqual(approvals.count, chooseAudio ? 1 : 0)
            if let approval = approvals.first {
                XCTAssertEqual(approval.status, 200)
                XCTAssertTrue(approval.authorized)
                XCTAssertEqual(approval.item, stock.root)
                XCTAssertEqual(Set(approval.editionSources ?? []), Set(stock.editions.map(\.source)))
                XCTAssertEqual(opened.first?.event, "editionApproval")
            }
            let negotiations = opened.filter { $0.event == "negotiate" }
            XCTAssertEqual(negotiations.map(\.allowsDirectPlay), usesFallback ? [true, false] : [true])
            XCTAssertEqual(negotiations.map(\.requestedAudioIndex), usesFallback ? [nil, edition.audio] : [nil])
            XCTAssertEqual(negotiations.map(\.requestedSubtitleIndex), usesFallback ? [nil, caption?.index] : [nil])
            XCTAssertTrue(negotiations.allSatisfy {
                $0.item == stock.root && $0.source == edition.source && $0.authorized
            })

            let anchor: Event
            if let caption {
                let screenshot = try await verifyAlternateAACVisibleText(
                    caption.cue, decoys: (edition.captionDecoys ?? []) + ["Automatic edition caption"]
                )
                let photo = XCTAttachment(screenshot: screenshot)
                photo.name = "Exact alternate edition \(captionIntent?.rawValue ?? "") caption intent"
                photo.lifetime = .keepAlways
                add(photo)
            }
            if usesFallback {
                let unused = try XCTUnwrap(negotiations.first?.session)
                let release = try XCTUnwrap(opened.firstIndex {
                    $0.event == "encoderRelease" && $0.session == unused && $0.status == 204 && $0.authorized
                })
                let fallback = try XCTUnwrap(opened.firstIndex { $0.event == "negotiate" && $0.allowsDirectPlay == false })
                XCTAssertLessThan(release, fallback)
                let playing = try await wait("Exact incompatible HLS must advance on the selected original clock.") {
                    $0.contains { $0.event == "progress" && $0.session == session && ($0.ticks ?? 0) > edition.startTicks }
                }
                anchor = try XCTUnwrap(playing.last { $0.event == "progress" && $0.session == session })
            } else {
                remote.press(.playPause)
                let paused = try await wait("Native Pause must hold the exact authorized edition.") {
                    $0.contains { $0.event == "progress" && $0.session == session && $0.paused == true }
                }
                anchor = try XCTUnwrap(paused.last { $0.event == "progress" && $0.session == session && $0.paused == true })
                verifyNativeAudio(chooseAudio ? "Japanese" : "English")
            }

            for _ in 0..<3 where close.exists {
                remote.press(.menu)
                if close.waitForNonExistence(timeout: 2) { break }
            }
            XCTAssertTrue(close.waitForNonExistence(timeout: 8) && play.exists, app.debugDescription)
            let ended = try await wait("Back must send one accepted Stop for the exact edition.") {
                $0.contains { $0.event == "stop" && $0.session == session && $0.status == 204 }
                    && (!usesFallback || $0.contains { $0.event == "encoderRelease" && $0.session == session && $0.status == 204 })
            }
            let stops = ended.filter { $0.event == "stop" }
            XCTAssertEqual(stops.count, 1)
            let stop = try XCTUnwrap(stops.first)
            XCTAssertEqual(stop.item, stock.root)
            XCTAssertEqual(stop.source, edition.source)
            XCTAssertTrue(stop.authorized)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(stop.ticks), try XCTUnwrap(anchor.ticks))
            if !usesFallback { XCTAssertEqual(stop.ticks, anchor.ticks) }
            XCTAssertEqual(ended.filter { $0.event == "edl" }.map(\.source), [edition.source])
            XCTAssertEqual(ended.filter { $0.event == "start" }.map(\.session), [session])
            XCTAssertEqual(ended.filter { $0.event == "encoderRelease" }.count, usesFallback ? 2 : 0)
            func normalized(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
            XCTAssertTrue(ended.allSatisfy { $0.authorized && normalized($0.item) == normalized(stock.root)
                && ($0.source == nil || $0.source == edition.source) })
            let reads = ended.filter { $0.event == "subtitle" }
            if !usesFallback && captionIntent == .subrip {
                XCTAssertEqual(reads.map(\.subtitleIndex), [caption?.index])
                XCTAssertTrue(reads.allSatisfy { $0.authorized && $0.item == stock.root && $0.source == edition.source && $0.status == 200 })
            } else {
                XCTAssertTrue(reads.isEmpty)
            }
            XCTAssertFalse(ended.contains { (300..<400).contains($0.status) })
            if usesFallback {
                XCTAssertFalse(ended.contains { $0.event == "stream" })
                XCTAssertTrue(ended.contains { $0.event == "hls" && $0.session == session && $0.status == 200
                    && $0.hlsAudioIndex == edition.audio
                    && (captionIntent == nil || $0.hlsSubtitleIndex == caption?.index) })
            } else {
                XCTAssertFalse(ended.contains { $0.event == "hls" })
                XCTAssertTrue(ended.contains { $0.event == "stream" && $0.session == session && $0.source == edition.source
                    && [200, 206].contains($0.status) })
            }
        }

        chooseEdition(selected.edition)
        try await playEdition(selected, chooseAudio: true, usesFallback: incompatible, captionIntent: intent)
        if !incompatible {
            chooseEdition(stock.editions[0].edition)
            if intent == nil {
                try await playEdition(stock.editions[0], chooseAudio: false, usesFallback: false)
            } else {
                XCTAssertEqual(app.buttons["detail.audio"].firstMatch.value as? String, "Automatic")
                XCTAssertEqual(app.buttons["detail.subtitles"].firstMatch.value as? String, "Automatic")
            }
        }
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsAACKeepsExactDirectPlay() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsAAC(.direct)
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsAACUsesExactIncompatibleFallback() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsAAC(.incompatible)
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsAACUsesExactAmbiguousFallback() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsAAC(.ambiguous)
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsAACAndOffKeepExactDirectPlay() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsAAC(.direct, subtitlesOff: true)
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsAACAndOffUseExactIncompatibleFallback() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsAAC(.incompatible, subtitlesOff: true)
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsAACWithEmbeddedKeepsExactDirectPlay() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsAAC(.direct, captionFormat: "embedded")
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsAACWithSubRipKeepsExactDirectPlay() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsAAC(.direct, captionFormat: "subrip")
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsAACWithSubRipUsesExactIncompatibleFallback() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsAAC(.incompatible, captionFormat: "subrip")
    }

    private enum MovieAACMode: Int { case direct, incompatible, ambiguous }

    @MainActor
    private func verifyStockJellyfinAppleTVMovieDetailsAAC(_ mode: MovieAACMode, subtitlesOff: Bool = false, captionFormat: String? = nil) async throws {
        struct Movie: Decodable {
            let item: String
            let source: String
            let track: Int
            let audioName: String
            let captionName: String?
            let captionTrack: Int?
            let cue: String?
            let decoys: [String]?
            let textFormat: String?
            let variant: String?
            let startTicks: Int64
        }
        struct Receipt: Decodable { let events: [Event] }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let libraryID = env["MOONFIN_BROWSE_SEARCH_OWNED"],
              let data = env["MOONFIN_TV_MOVIE_AAC"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the canonical stock Jellyfin Movie AAC fixture.")
        }
        let movies = try JSONDecoder().decode([Movie].self, from: data)
        continueAfterFailure = false
        let movie: Movie
        if let captionFormat {
            let variant: String = switch mode {
                case .direct: "direct"
                case .ambiguous: "ambiguous"
                case .incompatible: "incompatible"
            }
            movie = try XCTUnwrap(movies.first { $0.textFormat == captionFormat && $0.variant == variant })
            XCTAssertNotNil(movie.captionTrack)
            XCTAssertNotNil(movie.cue)
        } else {
            XCTAssertEqual(movies.count, 3)
            movie = movies[mode.rawValue]
        }
        let expectedSubtitle = movie.captionName ?? (subtitlesOff ? "Off" : "Automatic")
        let subtitleIndex = subtitlesOff ? -1 : movie.captionTrack
        XCTAssertEqual(movie.item, movie.source)
        func events() async throws -> [Event] {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        let previous = try await events().count
        func reports() async throws -> [Event] { Array(try await events().dropFirst(previous)) }
        func wait(_ description: String, matching predicate: ([Event]) -> Bool) async throws -> [Event] {
            let deadline = ContinuousClock.now + .seconds(22)
            var ledger = try await reports()
            while !predicate(ledger), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                ledger = try await reports()
            }
            XCTAssertTrue(predicate(ledger), description)
            return ledger
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(control, in: app, remote: remote, moving: directions)
        }
        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists else { return false }
            return item.hasFocus || app.cells.containing(.button, identifier: item.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.matching(NSPredicate(format: "label == %@", item.label)).allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        let library = element("catalog.library.\(libraryID)")
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        select(library, moving: [.down, .down, .right, .down, .right])
        let card = element("catalog.item.\(movie.item)")
        let cards = movies.map { element("catalog.item.\($0.item)") }
        XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
        for direction in [XCUIRemote.Button.down, .right, .down, .down] where !cards.contains(where: focused) {
            remote.press(direction)
        }
        for _ in 0..<4 where !focused(card) {
            guard let current = cards.first(where: focused) else { break }
            remote.press(current.frame.midX < card.frame.midX ? .right : .left)
        }
        select(card, moving: [])
        let subtitles = app.buttons["detail.subtitles"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        XCTAssertTrue(subtitles.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(subtitles.value as? String, "Automatic")
        XCTAssertEqual(audio.value as? String, "Automatic")
        select(audio, moving: [.down, .down, .down, .right, .down, .right])
        let track = app.buttons[movie.audioName].firstMatch
        select(track, moving: Array(repeating: .down, count: 7))
        XCTAssertTrue(track.waitForNonExistence(timeout: 8))
        if subtitlesOff || captionFormat != nil {
            select(subtitles, moving: [.right, .down, .right, .down])
            let caption = app.buttons[expectedSubtitle].firstMatch
            select(caption, moving: Array(repeating: .down, count: 7))
            XCTAssertTrue(caption.waitForNonExistence(timeout: 8))
        }
        XCTAssertEqual(audio.value as? String, movie.audioName)
        XCTAssertEqual(subtitles.value as? String, expectedSubtitle)
        let beforePlay = try await reports()
        XCTAssertTrue(beforePlay.isEmpty)
        let play = app.buttons["detail.play"].firstMatch
        select(play, moving: [.up, .up, .up, .left, .left, .left, .up, .left])

        let direct = mode == .direct
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)
        let opened = try await wait("The exact Movie must start at its original EDL opening.") {
            $0.contains { $0.event == "start" && $0.item == movie.item && $0.source == movie.source }
        }
        let started = try XCTUnwrap(opened.first { $0.event == "start" })
        let session = try XCTUnwrap(started.session)
        XCTAssertEqual(started.status, 204)
        XCTAssertEqual(started.ticks, movie.startTicks)
        XCTAssertEqual(started.method, direct ? "DirectPlay" : "Transcode")
        let negotiations = opened.filter { $0.event == "negotiate" }
        XCTAssertEqual(negotiations.map(\.allowsDirectPlay), direct ? [true] : [true, false])
        XCTAssertEqual(negotiations.map(\.requestedAudioIndex), direct ? [nil] : [nil, movie.track])
        XCTAssertEqual(negotiations.map(\.requestedSubtitleIndex), direct ? [nil] : [nil, subtitleIndex])
        XCTAssertTrue(negotiations.allSatisfy {
            $0.item == movie.item && $0.source == movie.source && $0.authorized
        })
        if mode == .incompatible {
            let unused = try XCTUnwrap(negotiations.first?.session)
            let retired = try XCTUnwrap(opened.firstIndex {
                $0.event == "encoderRelease" && $0.session == unused && $0.status == 204 && $0.authorized
            })
            let fallback = try XCTUnwrap(opened.firstIndex { $0.event == "negotiate" && $0.allowsDirectPlay == false })
            XCTAssertLessThan(retired, fallback)
        } else {
            XCTAssertFalse(opened.contains { $0.event == "encoderRelease" })
        }

        if let cue = movie.cue {
            let deadline = ContinuousClock.now + .seconds(8)
            var authoredFrame: XCUIScreenshot?
            while ContinuousClock.now < deadline {
                let screenshot = XCUIScreen.main.screenshot()
                let recognition = VNRecognizeTextRequest()
                try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
                let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                if text.localizedCaseInsensitiveContains(cue) {
                    XCTAssertFalse((movie.decoys ?? []).contains { text.localizedCaseInsensitiveContains($0) })
                    authoredFrame = screenshot
                    break
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            let photo = XCTAttachment(screenshot: try XCTUnwrap(authoredFrame, "The exact authored text cue must be visible."))
            photo.name = "Exact selected AAC and \(movie.textFormat ?? "") cue on the original Movie"
            photo.lifetime = .keepAlways
            add(photo)
        }

        func original(_ event: Event) -> Bool {
            event.authorized && event.item == movie.item && event.source == movie.source && event.session == session
        }
        func openNativeTrackMenu(_ identifier: String) {
            let controls = ["Playback Options", "Playback Timeline", "Playback Speed", "AVAudibleSettings",
                            "AVLegibleSettings", "Playback Info", "Quality"].map { app.cells[$0].firstMatch }
            let target = app.cells[identifier].firstMatch
            for direction in [XCUIRemote.Button.up, .up, .down, .up] where !controls.contains(where: { $0.exists && $0.hasFocus }) {
                remote.press(direction)
            }
            XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<8 {
                if target.hasFocus { break }
                guard let focus = controls.first(where: { $0.exists && $0.hasFocus }) else { break }
                remote.press(focus.frame.midX < target.frame.midX ? .right : .left)
            }
            XCTAssertTrue(target.hasFocus, app.debugDescription)
            remote.press(.select)
        }
        func verifyJapaneseAudio() {
            openNativeTrackMenu("AVAudibleSettings")
            let languages = app.cells.matching(identifier: "AVLanguagesMenu")
            let japaneseRows = app.cells.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese"))
            if !japaneseRows.firstMatch.waitForExistence(timeout: 2), languages.firstMatch.exists {
                for _ in 0..<5 where !languages.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(.down) }
                XCTAssertTrue(languages.allElementsBoundByIndex.contains(where: \.hasFocus))
                remote.press(.select)
            }
            XCTAssertTrue(japaneseRows.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(japaneseRows.allElementsBoundByIndex.contains { $0.isSelected || $0.label.hasPrefix("selected") },
                          "The native audio track must still be the explicitly selected Japanese stream.")
            let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            photo.name = "Apple TV native AVKit exact Japanese AAC"
            photo.lifetime = .keepAlways
            add(photo)
            for _ in 0..<2 where japaneseRows.firstMatch.exists || languages.firstMatch.exists { remote.press(.menu) }
            XCTAssertTrue(japaneseRows.firstMatch.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
        }

        let anchor: Event
        if direct {
            remote.press(.playPause)
            let paused = try await wait("Native Play/Pause must hold the exact selected Movie.") {
                $0.contains { $0.event == "progress" && original($0) && $0.paused == true }
            }
            anchor = try XCTUnwrap(paused.last { $0.event == "progress" && original($0) && $0.paused == true })
            verifyJapaneseAudio()
            if subtitlesOff {
                openNativeTrackMenu("AVLegibleSettings")
                let off = app.cells.containing(.staticText, identifier: "Off").firstMatch
                XCTAssertTrue(off.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(off.isSelected || off.images["checkmark"].exists, app.debugDescription)
                let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                photo.name = "Apple TV AVKit native Subtitles Off"
                photo.lifetime = .keepAlways
                add(photo)
                remote.press(.menu)
                XCTAssertTrue(off.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
            }
        } else {
            func advanced(_ event: Event) -> Bool {
                event.event == "progress" && original(event) && event.paused == false && (event.ticks ?? 0) > movie.startTicks
            }
            let played = try await wait("The exact HLS fallback must advance beyond the original opening.") {
                $0.contains(where: advanced)
            }
            anchor = try XCTUnwrap(played.last(where: advanced))
        }
        if subtitlesOff {
            XCTAssertLessThan(try XCTUnwrap(anchor.ticks), 350_000_000, "The forced fixture cue must still be active on the source clock.")
            let screenshot = XCUIScreen.main.screenshot()
            let recognition = VNRecognizeTextRequest()
            try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
            let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            XCTAssertFalse(text.localizedCaseInsensitiveContains("Automatic English caption"))
        }
        for _ in 0..<3 where close.exists {
            remote.press(.menu)
            if close.waitForNonExistence(timeout: 2) { break }
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8) && play.exists, app.debugDescription)
        let ended = try await wait("Back must accept one Stop for the exact original.") {
            $0.contains { $0.event == "stop" && original($0) && $0.status == 204 }
                && (direct || $0.contains { $0.event == "encoderRelease" && $0.session == session && $0.status == 204 })
        }
        let stops = ended.filter { $0.event == "stop" }
        XCTAssertEqual(stops.count, 1)
        let stop = try XCTUnwrap(stops.first)
        if direct { XCTAssertEqual(stop.ticks, anchor.ticks) }
        else { XCTAssertGreaterThanOrEqual(try XCTUnwrap(stop.ticks), try XCTUnwrap(anchor.ticks)) }
        XCTAssertEqual(ended.filter { $0.event == "start" }.map(\.session), [session])
        XCTAssertEqual(ended.filter { $0.event == "edl" }.map(\.source), [movie.source])
        XCTAssertFalse(ended.contains { (300..<400).contains($0.status) })
        XCTAssertEqual(ended.filter { $0.event == "encoderRelease" }.count, mode == .incompatible ? 2 : direct ? 0 : 1)
        func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(ended.allSatisfy { $0.authorized && normalized($0.item) == normalized(movie.item)
            && ($0.source == nil || $0.source == movie.source) })
        let subtitleReads = ended.filter { $0.event == "subtitle" }
        if direct && captionFormat == "subrip" {
            XCTAssertEqual(subtitleReads.map(\.subtitleIndex), [movie.captionTrack])
            XCTAssertTrue(subtitleReads.allSatisfy { $0.authorized && $0.source == movie.source && $0.status == 200 })
        } else {
            XCTAssertTrue(subtitleReads.isEmpty)
        }
        if direct {
            XCTAssertTrue(ended.contains { $0.event == "stream" && original($0) && [200, 206].contains($0.status) })
            XCTAssertFalse(ended.contains { $0.event == "hls" })
        } else {
            XCTAssertFalse(ended.contains { $0.event == "stream" })
            XCTAssertTrue(ended.contains { $0.event == "hls" && $0.session == session && $0.status == 200
                && $0.hlsAudioIndex == movie.track
                && (subtitleIndex == nil || $0.hlsSubtitleIndex == subtitleIndex)
                && (captionFormat == nil || $0.hlsSubtitleMethod?.lowercased() == "encode") })
        }
    }

    @MainActor
    func testStockJellyfinAppleTVMovieEmbeddedTextKeepsExactDirectPlay() async throws {
        try await verifyStockJellyfinAppleTVMovieEmbeddedText(.direct)
    }

    @MainActor
    func testStockJellyfinAppleTVMovieEmbeddedTextUsesExactIncompatibleFallback() async throws {
        try await verifyStockJellyfinAppleTVMovieEmbeddedText(.incompatible)
    }

    @MainActor
    func testStockJellyfinAppleTVMovieEmbeddedTextUsesExactAmbiguousFallback() async throws {
        try await verifyStockJellyfinAppleTVMovieEmbeddedText(.ambiguous)
    }

    private enum MovieEmbeddedTextMode: Int { case direct, incompatible, ambiguous }

    @MainActor
    private func verifyStockJellyfinAppleTVMovieEmbeddedText(_ mode: MovieEmbeddedTextMode) async throws {
        struct Movie: Decodable {
            let item: String
            let source: String
            let track: Int
            let captionName: String
            let cue: String
            let decoys: [String]
            let startTicks: Int64
        }
        struct Receipt: Decodable { let events: [Event] }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let libraryID = env["MOONFIN_BROWSE_SEARCH_OWNED"],
              let data = env["MOONFIN_TV_MOVIE_EMBEDDED_TEXT"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the canonical stock Jellyfin embedded Movie text fixture.")
        }
        let movies = try JSONDecoder().decode([Movie].self, from: data)
        continueAfterFailure = false
        XCTAssertEqual(movies.count, 3)
        let movie = movies[mode.rawValue]
        XCTAssertEqual(movie.item, movie.source)
        func events() async throws -> [Event] {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        let previous = try await events().count
        func reports() async throws -> [Event] { Array(try await events().dropFirst(previous)) }
        func wait(_ description: String, matching predicate: ([Event]) -> Bool) async throws -> [Event] {
            let deadline = ContinuousClock.now + .seconds(22)
            var ledger = try await reports()
            while !predicate(ledger), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                ledger = try await reports()
            }
            XCTAssertTrue(predicate(ledger), description)
            return ledger
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(control, in: app, remote: remote, moving: directions)
        }
        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists else { return false }
            return item.hasFocus || app.cells.containing(.button, identifier: item.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.matching(NSPredicate(format: "label == %@", item.label)).allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        let library = element("catalog.library.\(libraryID)")
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        select(library, moving: [.down, .down, .right, .down, .right])
        let card = element("catalog.item.\(movie.item)")
        let cards = movies.map { element("catalog.item.\($0.item)") }
        XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
        for direction in [XCUIRemote.Button.down, .right, .down, .down] where !cards.contains(where: focused) {
            remote.press(direction)
        }
        for _ in 0..<4 where !focused(card) {
            guard let current = cards.first(where: focused) else { break }
            remote.press(current.frame.midX < card.frame.midX ? .right : .left)
        }
        select(card, moving: [])
        let subtitles = app.buttons["detail.subtitles"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        XCTAssertTrue(subtitles.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(subtitles.value as? String, "Automatic")
        select(subtitles, moving: [.down, .down, .down, .right, .down, .right])
        let track = app.buttons[movie.captionName].firstMatch
        select(track, moving: Array(repeating: .down, count: 7))
        XCTAssertTrue(track.waitForNonExistence(timeout: 8))
        XCTAssertEqual(subtitles.value as? String, movie.captionName)
        XCTAssertEqual(audio.value as? String, "Automatic")
        let beforePlay = try await reports()
        XCTAssertTrue(beforePlay.isEmpty)
        let play = app.buttons["detail.play"].firstMatch
        select(play, moving: [.up, .up, .up, .left, .left, .left, .up, .left])

        let direct = mode == .direct
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)
        let opened = try await wait("The exact Movie must start at its original EDL opening.") {
            $0.contains { $0.event == "start" && $0.item == movie.item && $0.source == movie.source }
        }
        let started = try XCTUnwrap(opened.first { $0.event == "start" })
        let session = try XCTUnwrap(started.session)
        XCTAssertEqual(started.status, 204)
        XCTAssertEqual(started.ticks, movie.startTicks)
        XCTAssertEqual(started.method, direct ? "DirectPlay" : "Transcode")
        let negotiations = opened.filter { $0.event == "negotiate" }
        XCTAssertEqual(negotiations.map(\.allowsDirectPlay), direct ? [true] : [true, false])
        XCTAssertEqual(negotiations.map(\.requestedSubtitleIndex), direct ? [nil] : [nil, movie.track])
        XCTAssertTrue(negotiations.allSatisfy {
            $0.item == movie.item && $0.source == movie.source && $0.authorized && $0.requestedAudioIndex == nil
        })
        if mode == .incompatible {
            let unused = try XCTUnwrap(negotiations.first?.session)
            let retired = try XCTUnwrap(opened.firstIndex {
                $0.event == "encoderRelease" && $0.session == unused && $0.status == 204 && $0.authorized
            })
            let fallback = try XCTUnwrap(opened.firstIndex { $0.event == "negotiate" && $0.allowsDirectPlay == false })
            XCTAssertLessThan(retired, fallback)
        } else {
            XCTAssertFalse(opened.contains { $0.event == "encoderRelease" })
        }

        let deadline = ContinuousClock.now + .seconds(12)
        var captured: XCUIScreenshot?
        while ContinuousClock.now < deadline {
            let screenshot = XCUIScreen.main.screenshot()
            let recognition = VNRecognizeTextRequest()
            try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
            let labels = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            if labels.localizedCaseInsensitiveContains(movie.cue) {
                XCTAssertFalse(movie.decoys.contains { labels.localizedCaseInsensitiveContains($0) })
                captured = screenshot
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        let picture = XCTAttachment(screenshot: try XCTUnwrap(captured, "The exact chosen French Movie caption must be visible."))
        picture.name = "Apple TV \(direct ? "Native Direct Play" : "Server Encode") exact French embedded Movie caption"
        picture.lifetime = .keepAlways
        add(picture)
        XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)

        func original(_ event: Event) -> Bool {
            event.authorized && event.item == movie.item && event.source == movie.source && event.session == session
        }
        let anchor: Event
        if direct {
            remote.press(.playPause)
            _ = try await wait("Native Play/Pause must hold the exact Movie.") {
                $0.contains { $0.event == "progress" && original($0) && $0.paused == true }
            }
            let method = element("playback.information.method")
            openNativeTVContentTab("Playback Info", showing: method, in: app, remote: remote)
            XCTAssertEqual(method.value as? String, "Direct Play")
            remote.press(.menu)
            XCTAssertTrue(method.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
            let count = try await reports().count
            remote.press(.playPause)
            let resumed = try await wait("The first bare Play/Pause after Info Back must resume the same video.") {
                $0.dropFirst(count).contains { $0.event == "progress" && original($0) && $0.paused == false }
            }
            remote.press(.playPause)
            let paused = try await wait("Native Play/Pause must pause the same video again.") {
                $0.dropFirst(resumed.count).contains { $0.event == "progress" && original($0) && $0.paused == true }
            }
            anchor = try XCTUnwrap(paused.last { $0.event == "progress" && original($0) && $0.paused == true })
        } else {
            func advanced(_ event: Event) -> Bool {
                event.event == "progress" && original(event) && event.paused == false && (event.ticks ?? 0) > movie.startTicks
            }
            let played = try await wait("The exact HLS fallback must advance beyond the original opening.") {
                $0.contains(where: advanced)
            }
            anchor = try XCTUnwrap(played.last(where: advanced))
        }
        for _ in 0..<3 where close.exists {
            remote.press(.menu)
            if close.waitForNonExistence(timeout: 2) { break }
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8) && play.exists, app.debugDescription)
        let ended = try await wait("Back must accept one Stop for the exact original.") {
            $0.contains { $0.event == "stop" && original($0) && $0.status == 204 }
                && (direct || $0.contains { $0.event == "encoderRelease" && $0.session == session && $0.status == 204 })
        }
        let stops = ended.filter { $0.event == "stop" }
        XCTAssertEqual(stops.count, 1)
        let stop = try XCTUnwrap(stops.first)
        if direct { XCTAssertEqual(stop.ticks, anchor.ticks) }
        else { XCTAssertGreaterThanOrEqual(try XCTUnwrap(stop.ticks), try XCTUnwrap(anchor.ticks)) }
        XCTAssertEqual(ended.filter { $0.event == "start" }.map(\.session), [session])
        XCTAssertEqual(ended.filter { $0.event == "edl" }.map(\.source), [movie.source])
        XCTAssertFalse(ended.contains { $0.event == "subtitle" || (300..<400).contains($0.status) })
        XCTAssertEqual(ended.filter { $0.event == "encoderRelease" }.count, mode == .incompatible ? 2 : direct ? 0 : 1)
        func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(ended.allSatisfy { $0.authorized && normalized($0.item) == normalized(movie.item)
            && ($0.source == nil || $0.source == movie.source) })
        if direct {
            XCTAssertTrue(ended.contains { $0.event == "stream" && original($0) && [200, 206].contains($0.status) })
            XCTAssertFalse(ended.contains { $0.event == "hls" })
        } else {
            XCTAssertFalse(ended.contains { $0.event == "stream" })
            XCTAssertTrue(ended.contains { $0.event == "hls" && $0.session == session && $0.status == 200
                && $0.hlsSubtitleIndex == movie.track && $0.hlsSubtitleMethod?.lowercased() == "encode" })
        }
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsSubRipKeepsExactDirectPlay() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsSubRip(.direct)
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsSubRipUsesExactFallback() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsSubRip(.incompatible)
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsSubRipRefusesRedirect() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsSubRip(.redirect)
    }

    private enum MovieSubRipMode: Int { case direct, incompatible, redirect }

    @MainActor
    private func verifyStockJellyfinAppleTVMovieDetailsSubRip(_ mode: MovieSubRipMode) async throws {
        struct Movie: Decodable {
            let item: String
            let source: String
            let track: Int
            let captionName: String
            let cue: String
            let startTicks: Int64
        }
        struct Receipt: Decodable { let events: [Event] }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let libraryID = env["MOONFIN_BROWSE_SEARCH_OWNED"],
              let data = env["MOONFIN_TV_MOVIE_EXTERNAL_SUBRIP"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the canonical stock Jellyfin Movie SubRip fixture.")
        }
        let movies = try JSONDecoder().decode([Movie].self, from: data)
        continueAfterFailure = false
        XCTAssertEqual(movies.count, 3)
        let movie = movies[mode.rawValue]
        XCTAssertEqual(movie.item, movie.source)
        func events() async throws -> [Event] {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        let previous = try await events().count
        func reports() async throws -> [Event] { Array(try await events().dropFirst(previous)) }
        func wait(_ description: String, matching predicate: ([Event]) -> Bool) async throws -> [Event] {
            let deadline = ContinuousClock.now + .seconds(22)
            var ledger = try await reports()
            while !predicate(ledger), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                ledger = try await reports()
            }
            XCTAssertTrue(predicate(ledger), description)
            return ledger
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(control, in: app, remote: remote, moving: directions)
        }
        func focused(_ item: XCUIElement) -> Bool {
            guard item.exists else { return false }
            return item.hasFocus || app.cells.containing(.button, identifier: item.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.matching(NSPredicate(format: "label == %@", item.label)).allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        let library = element("catalog.library.\(libraryID)")
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        select(library, moving: [.down, .down, .right, .down, .right])
        let card = element("catalog.item.\(movie.item)")
        let cards = movies.map { element("catalog.item.\($0.item)") }
        XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
        for direction in [XCUIRemote.Button.down, .right, .down, .down] where !cards.contains(where: focused) {
            remote.press(direction)
        }
        for _ in 0..<4 where !focused(card) {
            guard let current = cards.first(where: focused) else { break }
            remote.press(current.frame.midX < card.frame.midX ? .right : .left)
        }
        select(card, moving: [])
        let subtitles = app.buttons["detail.subtitles"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        XCTAssertTrue(subtitles.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(subtitles.value as? String, "Automatic")
        select(subtitles, moving: [.down, .down, .down, .right, .down, .right])
        let track = app.buttons[movie.captionName].firstMatch
        select(track, moving: Array(repeating: .down, count: 7))
        XCTAssertTrue(track.waitForNonExistence(timeout: 8))
        XCTAssertEqual(subtitles.value as? String, movie.captionName)
        XCTAssertEqual(audio.value as? String, "Automatic")
        let beforePlay = try await reports()
        XCTAssertTrue(beforePlay.isEmpty)
        let play = app.buttons["detail.play"].firstMatch
        select(play, moving: [.up, .up, .up, .left, .left, .left, .up, .left])

        if mode == .redirect {
            let failure = app.alerts["Playback Unavailable"].firstMatch
            XCTAssertTrue(failure.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(failure.staticTexts["The selected subtitle is unavailable."].exists, app.debugDescription)
            XCTAssertFalse(failure.buttons["Try Server Transcoding"].exists)
            let refused = try await reports()
            XCTAssertEqual(refused.map(\.event), ["negotiate", "subtitle"])
            let read = try XCTUnwrap(refused.last)
            XCTAssertEqual(read.status, 302)
            XCTAssertEqual(read.item, movie.item)
            XCTAssertEqual(read.source, movie.source)
            XCTAssertEqual(read.subtitleIndex, movie.track)
            XCTAssertTrue(read.authorized)
            select(failure.buttons["Close Player"].firstMatch, moving: [.down, .up])
            XCTAssertTrue(failure.waitForNonExistence(timeout: 8) && play.exists, app.debugDescription)
            let final = try await reports()
            XCTAssertEqual(final.map(\.event), refused.map(\.event), "Refusal must send no redirected read, alternate request, or playback report.")
            return
        }

        let direct = mode == .direct
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)
        let started = try await wait("The exact Movie must start at its original EDL opening.") {
            $0.contains { $0.event == "start" && $0.item == movie.item && $0.source == movie.source }
        }
        let start = try XCTUnwrap(started.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.method, direct ? "DirectPlay" : "Transcode")
        XCTAssertEqual(start.ticks, movie.startTicks)
        XCTAssertEqual(start.status, 204)
        let negotiations = started.filter { $0.event == "negotiate" }
        XCTAssertEqual(negotiations.map(\.allowsDirectPlay), direct ? [true] : [true, false])
        XCTAssertEqual(negotiations.map(\.requestedSubtitleIndex), direct ? [nil] : [nil, movie.track])
        XCTAssertTrue(negotiations.allSatisfy {
            $0.item == movie.item && $0.source == movie.source && $0.authorized && $0.requestedAudioIndex == nil
        })
        func original(_ event: Event) -> Bool {
            event.authorized && event.item == movie.item && event.source == movie.source && event.session == session
        }
        let anchor: Event
        if direct {
            let exactRead = try XCTUnwrap(started.firstIndex { $0.event == "subtitle" && $0.status == 200 })
            let startReport = try XCTUnwrap(started.firstIndex { $0.event == "start" })
            XCTAssertLessThan(exactRead, startReport)
            XCTAssertEqual(started[exactRead].subtitleIndex, movie.track)
            XCTAssertEqual(started[exactRead].source, movie.source)
            let cue = app.staticTexts["playback.subtitleText"].firstMatch
            XCTAssertTrue(cue.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(cue.label, movie.cue)
            XCTAssertFalse(app.staticTexts["playback.secondarySubtitleText"].exists)
            remote.press(.playPause)
            _ = try await wait("The first remote Play/Pause must hold the exact Movie.") {
                $0.contains { $0.event == "progress" && original($0) && $0.paused == true }
            }
            let shot = XCUIScreen.main.screenshot()
            let ink = try measureCaptionGlyphs(cue, screenshot: shot, in: app)
            XCTAssertGreaterThan(ink.pixels, 100)
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = "Apple TV Direct Play exact French external SubRip, \(ink.pixels) visible glyph pixels"
            attachment.lifetime = .keepAlways
            add(attachment)

            let primary = element("playback.captions.primary")
            let method = element("playback.information.method")
            openNativeTVContentTab("External Subtitles", showing: primary, in: app, remote: remote)
            XCTAssertTrue(primary.value as? String == movie.captionName || primary.label.hasSuffix(movie.captionName), app.debugDescription)
            openNativeTVContentTab("Playback Info", showing: method, in: app, remote: remote)
            XCTAssertEqual(method.value as? String, "Direct Play")
            remote.press(.menu)
            XCTAssertTrue(method.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
            let count = try await reports().count
            remote.press(.playPause)
            let resumed = try await wait("The first bare Play/Pause after Info Back must resume the same video.") {
                $0.dropFirst(count).contains { $0.event == "progress" && original($0) && $0.paused == false }
            }
            remote.press(.playPause)
            let paused = try await wait("Native Play/Pause must pause the same video again.") {
                $0.dropFirst(resumed.count).contains { $0.event == "progress" && original($0) && $0.paused == true }
            }
            anchor = try XCTUnwrap(paused.last { $0.event == "progress" && original($0) && $0.paused == true })
            openNativeTVContentTab("External Subtitles", showing: primary, in: app, remote: remote)
            select(element("playback.captions.primary.off"), moving: Array(repeating: .down, count: 8))
            XCTAssertTrue(primary.value as? String == "Off" || primary.label.hasSuffix("Off"), app.debugDescription)
            XCTAssertTrue(cue.waitForNonExistence(timeout: 8), "Off must clear the selected cue while the original remains paused.")
            remote.press(.menu)
            XCTAssertTrue(primary.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
        } else {
            let unused = try XCTUnwrap(negotiations.first?.session)
            XCTAssertNotEqual(unused, session)
            let retired = try XCTUnwrap(started.firstIndex {
                $0.event == "encoderRelease" && $0.session == unused && $0.status == 204 && $0.authorized
            })
            let fallback = try XCTUnwrap(started.firstIndex { $0.event == "negotiate" && $0.allowsDirectPlay == false })
            XCTAssertLessThan(retired, fallback)
            func advanced(_ event: Event) -> Bool {
                event.event == "progress" && original(event) && event.paused == false && (event.ticks ?? 0) > movie.startTicks
            }
            let played = try await wait("The exact HLS fallback must advance beyond the original opening.") {
                $0.contains(where: advanced)
            }
            anchor = try XCTUnwrap(played.last(where: advanced))
        }
        for _ in 0..<3 where close.exists {
            remote.press(.menu)
            if close.waitForNonExistence(timeout: 2) { break }
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8) && play.exists, app.debugDescription)
        let ended = try await wait("Back must accept one Stop for the exact original.") {
            $0.contains { $0.event == "stop" && original($0) && $0.status == 204 }
                && (direct || $0.contains { $0.event == "encoderRelease" && $0.session == session && $0.status == 204 })
        }
        let stops = ended.filter { $0.event == "stop" }
        XCTAssertEqual(stops.count, 1)
        let stop = try XCTUnwrap(stops.first)
        if direct {
            XCTAssertEqual(stop.ticks, anchor.ticks)
        } else {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(stop.ticks), try XCTUnwrap(anchor.ticks))
        }
        XCTAssertEqual(ended.filter { $0.event == "start" }.map(\.session), [session])
        XCTAssertEqual(ended.filter { $0.event == "edl" }.map(\.source), [movie.source])
        XCTAssertEqual(ended.filter { $0.event == "subtitle" }.map(\.subtitleIndex), direct ? [movie.track] : [])
        XCTAssertEqual(ended.filter { $0.event == "encoderRelease" }.count, direct ? 0 : 2)
        func normalizedID(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(ended.allSatisfy { $0.authorized && normalizedID($0.item) == normalizedID(movie.item)
            && ($0.source == nil || $0.source == movie.source) })
        if direct {
            XCTAssertTrue(ended.contains { $0.event == "stream" && original($0) && [200, 206].contains($0.status) })
            XCTAssertFalse(ended.contains { $0.event == "hls" })
        } else {
            XCTAssertTrue(ended.contains { $0.event == "hls" && $0.session == session && $0.status == 200
                && $0.hlsSubtitleIndex == movie.track && $0.hlsSubtitleMethod?.lowercased() == "encode" })
        }
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsOffKeepsTheExactNativeSource() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsOff(direct: true)
    }

    @MainActor
    func testStockJellyfinAppleTVMovieDetailsOffKeepsTheExactServerFallback() async throws {
        try await verifyStockJellyfinAppleTVMovieDetailsOff(direct: false)
    }

    @MainActor
    private func verifyStockJellyfinAppleTVMovieDetailsOff(direct: Bool) async throws {
        struct Movie: Decodable {
            let item: String
            let source: String
            let startTicks: Int64
        }
        struct Receipt: Decodable { let events: [Event] }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let libraryID = env["MOONFIN_BROWSE_SEARCH_OWNED"],
              let data = env["MOONFIN_TV_MOVIE_SUBTITLES_OFF"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the canonical stock Jellyfin Movie subtitle fixture.")
        }
        let movies = try JSONDecoder().decode([Movie].self, from: data)
        XCTAssertEqual(movies.count, 2)
        let movie = try XCTUnwrap(direct ? movies.first : movies.last)
        XCTAssertEqual(movie.item, movie.source)
        func events() async throws -> [Event] {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        let previous = try await events().count
        func reports() async throws -> [Event] { Array(try await events().dropFirst(previous)) }
        func wait(_ description: String, matching predicate: ([Event]) -> Bool) async throws -> [Event] {
            let deadline = ContinuousClock.now + .seconds(20)
            var ledger = try await reports()
            while !predicate(ledger), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(160))
                ledger = try await reports()
            }
            XCTAssertTrue(predicate(ledger), description)
            return ledger
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(control, in: app, remote: remote, moving: directions)
        }
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        let library = element("catalog.library.\(libraryID)")
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        select(library, moving: [.down, .down, .right, .down, .right])
        let card = element("catalog.item.\(movie.item)")
        select(card, moving: direct ? [.down, .right, .down, .down] : [.down, .right, .down, .right, .down, .right])
        let subtitles = app.buttons["detail.subtitles"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        XCTAssertTrue(subtitles.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(subtitles.value as? String, "Automatic")
        select(subtitles, moving: [.down, .down, .down, .right, .down, .right])
        let off = app.buttons["Off"].firstMatch
        select(off, moving: [.down, .down, .up, .down])
        XCTAssertTrue(off.waitForNonExistence(timeout: 8))
        XCTAssertEqual(subtitles.value as? String, "Off")
        XCTAssertEqual(audio.value as? String, "Automatic")
        let beforePlay = try await reports()
        XCTAssertTrue(beforePlay.isEmpty)
        let play = app.buttons["detail.play"].firstMatch
        select(play, moving: [.up, .up, .up, .left, .left, .left, .up, .left])
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)
        let started = try await wait("The exact canonical Movie must start at its original EDL opening.") {
            $0.contains { $0.event == "start" && $0.item == movie.item && $0.source == movie.source }
        }
        let start = try XCTUnwrap(started.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.method, direct ? "DirectPlay" : "Transcode")
        XCTAssertEqual(start.ticks, movie.startTicks)
        XCTAssertEqual(start.status, 204)
        let negotiations = started.filter { $0.event == "negotiate" }
        XCTAssertTrue(negotiations.allSatisfy {
            $0.item == movie.item && $0.source == movie.source && $0.authorized && $0.requestedAudioIndex == nil
        })
        XCTAssertEqual(negotiations.map(\.allowsDirectPlay), direct ? [true] : [true, false])
        XCTAssertEqual(negotiations.map(\.requestedSubtitleIndex), direct ? [nil] : [nil, -1])
        if !direct {
            let unused = try XCTUnwrap(negotiations.first?.session)
            XCTAssertNotEqual(unused, session)
            let retired = try XCTUnwrap(started.firstIndex {
                $0.event == "encoderRelease" && $0.session == unused && $0.status == 204 && $0.authorized
            })
            let fallback = try XCTUnwrap(started.firstIndex { $0.event == "negotiate" && $0.allowsDirectPlay == false })
            XCTAssertLessThan(retired, fallback)
        }
        func original(_ event: Event) -> Bool {
            event.authorized && event.item == movie.item && event.source == movie.source && event.session == session
        }
        remote.press(.playPause)
        let paused = try await wait("The first native Play/Pause must hold the exact Movie.") {
            $0.contains { $0.event == "progress" && original($0) && $0.paused == true }
        }
        var pause = try XCTUnwrap(paused.last { $0.event == "progress" && original($0) && $0.paused == true })
        if direct {
            let captions = element("playback.captions.primary")
            let method = element("playback.information.method")
            openNativeTVContentTab("External Subtitles", showing: captions, in: app, remote: remote)
            XCTAssertEqual(captions.value as? String, "Off")
            openNativeTVContentTab("Playback Info", showing: method, in: app, remote: remote)
            XCTAssertEqual(method.value as? String, "Direct Play")
            remote.press(.menu)
            XCTAssertTrue(method.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
            let count = try await reports().count
            remote.press(.playPause)
            let resumed = try await wait("The first bare Play/Pause after Info Back must resume the same video.") {
                $0.dropFirst(count).contains { $0.event == "progress" && original($0) && $0.paused == false }
            }
            remote.press(.playPause)
            let held = try await wait("Native Play/Pause must pause the same video again.") {
                $0.dropFirst(resumed.count).contains { $0.event == "progress" && original($0) && $0.paused == true }
            }
            pause = try XCTUnwrap(held.last { $0.event == "progress" && original($0) && $0.paused == true })
        }
        let pauseTicks = try XCTUnwrap(pause.ticks)
        XCTAssertGreaterThanOrEqual(pauseTicks, movie.startTicks)
        for _ in 0..<3 where close.exists {
            remote.press(.menu)
            if close.waitForNonExistence(timeout: 2) { break }
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8) && play.exists, app.debugDescription)
        let ended = try await wait("Back must accept one exact Stop and any active encoder release.") {
            $0.contains { $0.event == "stop" && original($0) && $0.status == 204 }
                && (direct || $0.contains { $0.event == "encoderRelease" && $0.session == session && $0.status == 204 })
        }
        XCTAssertEqual(ended.filter { $0.event == "start" }.map(\.session), [session])
        XCTAssertEqual(ended.filter { $0.event == "stop" }.map(\.ticks), [pauseTicks])
        XCTAssertEqual(ended.filter { $0.event == "edl" }.map(\.source), [movie.source])
        XCTAssertFalse(ended.contains { $0.event == "subtitle" })
        XCTAssertTrue(ended.filter { ["start", "progress", "stop"].contains($0.event) }.allSatisfy(original))
        func normalizedID(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
        let stream = direct ? "stream" : "hls"
        XCTAssertTrue(ended.contains {
            $0.event == stream && normalizedID($0.item) == normalizedID(movie.item) && $0.source == movie.source
                && $0.session == session && $0.authorized && [200, 206].contains($0.status)
        })
        XCTAssertEqual(ended.filter { $0.event == "encoderRelease" }.count, direct ? 0 : 2)
        if direct { XCTAssertFalse(ended.contains { $0.event == "hls" }) }
    }

    // The pinned TV Chapters browser uses the chosen source's names and original source times.
    @MainActor
    func testStockAppleTVNamedChaptersUseTheOriginalAuthorizedSourceClock() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let data = environment["MOONFIN_TV_STOCK_NAMED_CHAPTERS"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the disposable stock Apple TV named Chapters fixture.")
        }
        struct Stock: Decodable {
            struct Chapter: Decodable {
                let startTicks: Int64
                let name: String
                let tag: String?
            }
            let library: String
            let item: String
            let source: String
            let chapters: [Chapter]
            let neutral: Bool
            let pausedOnly: Bool
            let scrubAfterChapter: Bool
            let chapterPreviews: Bool
            let directPlay: Bool?
            let playbackInfoTab: String?
        }
        struct Receipt: Decodable {
            struct Manifest: Decodable {
                let media: Bool
                let hasOriginalChapterNames: Bool
                let containsDateRanges: Bool
            }
            struct ArtworkRequest: Decodable {
                let item: String
                let index: Int
                let tag: String?
                let status: Int
                let authorized: Bool
            }
            let events: [Event]
            let manifests: [Manifest]
            let artworkRequests: [ArtworkRequest]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func wait(_ description: String, matching predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(18)
            var state = try await receipt()
            while !predicate(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(170))
                state = try await receipt()
            }
            XCTAssertTrue(predicate(state), description)
            return state
        }

        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: data)
        let directPlay = stock.directPlay == true
        XCTAssertEqual(stock.chapters.map(\.name), ["Opening Signal", "The Relay Room", "Last Beacon"])
        XCTAssertEqual(stock.chapters.map(\.startTicks), [0, 240_000_000, 580_000_000])
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        if stock.playbackInfoTab == "hidden" { app.launchArguments += ["-hiddenOsdButtonsTv", "info"] }
        if stock.pausedOnly { app.launchArguments += ["-appleTvClickpadSeekMode", "pausedOnly"] }
        app.launch()
        defer { app.terminate() }
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func select(_ control: XCUIElement, _ directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(control, in: app, remote: remote, moving: directions)
        }
        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus || control.otherElements.firstMatch.exists && control.otherElements.firstMatch.hasFocus)
        }
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        let library = element("catalog.library.\(stock.library)")
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        select(library, [.down, .down, .right, .down, .right])
        select(element("catalog.item.\(stock.item)"), [.down, .right, .down, .down])
        if stock.chapterPreviews, !directPlay {
            let subtitles = app.buttons["detail.subtitles"].firstMatch
            select(subtitles, [.down, .down, .down, .right, .down, .right])
            let off = app.buttons["Off"].firstMatch
            select(off, [.down, .down, .up, .down])
            XCTAssertTrue(off.waitForNonExistence(timeout: 8))
            XCTAssertEqual(subtitles.value as? String, "Off")
            select(app.buttons["detail.play"].firstMatch, [.up, .up, .up, .left, .left, .left, .up, .left])
        } else {
            select(app.buttons["detail.play"].firstMatch, [.up, .left, .up])
        }
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12), app.debugDescription)
        let started = try await wait("The original authorized source must open on the chosen stock delivery method.") {
            let hasSource = $0.events.contains { $0.event == "start" && $0.item == stock.item && $0.source == stock.source }
            let hasStream = $0.events.contains {
                $0.event == "stream" && $0.item == stock.item && $0.source == stock.source && $0.authorized
                    && [200, 206].contains($0.status)
            }
            return hasSource && (directPlay ? hasStream : $0.manifests.contains(where: \.media))
        }
        let start = try XCTUnwrap(started.events.first { $0.event == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.status, 204)
        XCTAssertTrue(start.authorized)
        XCTAssertEqual(start.method, directPlay ? "DirectPlay" : "Transcode")
        XCTAssertEqual(start.ticks, 40_000_000)
        XCTAssertTrue(started.manifests.allSatisfy { !$0.hasOriginalChapterNames && !$0.containsDateRanges })
        func original(_ event: Event) -> Bool {
            event.authorized && event.item == stock.item && event.source == stock.source && event.session == session
        }
        func progress(_ event: Event) -> Bool { original(event) && event.event == "progress" }
        try await Task.sleep(for: .seconds(1))
        remote.press(.playPause)
        let paused = try await wait("Native Play/Pause pauses the exact current source.") {
            $0.events.contains { progress($0) && $0.paused == true }
        }
        let anchor = try XCTUnwrap(paused.events.last { progress($0) && $0.paused == true }?.ticks)
        XCTAssertGreaterThan(anchor, 40_000_000)
        XCTAssertLessThan(anchor, stock.chapters[1].startTicks)
        let lastChapter = stock.chapters[2]
        let farTitle = lastChapter.name
        let chapterStart = lastChapter.startTicks
        func chapterAction(_ title: String) -> XCUIElement {
            app.cells.containing(.staticText, identifier: title).firstMatch
        }
        let chapters = app.cells["Chapters"].firstMatch
        let speed = app.cells["Playback Speed"].firstMatch
        func revealChaptersMenu() {
            let transport = [app.cells["Playback Options"].firstMatch, app.cells["Audio Track"].firstMatch, chapters, speed,
                             app.cells["AVLegibleSettings"].firstMatch, app.cells["AVAudibleSettings"].firstMatch]
            if !speed.exists { remote.press(.up) }
            XCTAssertTrue(speed.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(chapters.waitForExistence(timeout: 8),
                          "The exact Jellyfin HLS source must expose a native named Chapters browser.")
            for direction in [XCUIRemote.Button.up, .up, .down, .up] where !transport.contains(where: focused) {
                remote.press(direction)
            }
            for _ in 0..<7 where !focused(chapters) {
                guard let active = transport.first(where: focused) else { break }
                remote.press(active.frame.midX < chapters.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(chapters), app.debugDescription)
            remote.press(.select)
        }
        func openChapters() {
            let first = chapterAction(stock.chapters[0].name)
            revealChaptersMenu()
            XCTAssertTrue(first.waitForExistence(timeout: 8), app.debugDescription)
            let actions = stock.chapters.map { chapterAction($0.name) }
            XCTAssertTrue(actions.allSatisfy(\.exists), app.debugDescription)
            XCTAssertEqual(actions.map { $0.frame.midY }, actions.map { $0.frame.midY }.sorted())
        }
        func captureNeutralChapterMenu(named name: String) async throws {
            guard stock.neutral else { return }
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            _ = try await receipt()
        }
        var held: Receipt
        if directPlay {
            let options = app.cells["Playback Options"].firstMatch
            let nativeControls = [options, speed, app.cells["AVLegibleSettings"].firstMatch, app.cells["AVAudibleSettings"].firstMatch]
            if !speed.exists { remote.press(.up) }
            XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)
            for direction in [XCUIRemote.Button.up, .up, .down, .up] where !nativeControls.contains(where: focused) {
                remote.press(direction)
            }
            for _ in 0..<7 where !focused(options) {
                guard let active = nativeControls.first(where: focused) else { break }
                remote.press(active.frame.midX < options.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(options), app.debugDescription)
            remote.press(.select)
            let next = app.cells.containing(.staticText, identifier: "Next").firstMatch
            select(next, [.up, .down, .down, .down, .down, .down])
            held = try await wait("The existing Direct Play chapter step must seek to the next original source chapter.") {
                $0.events.dropFirst(paused.events.count).contains {
                    progress($0) && $0.paused == true && $0.ticks == stock.chapters[1].startTicks
                }
            }
        } else {
            openChapters()
            try await captureNeutralChapterMenu(named: "Native title-only Chapters before Back")
            remote.press(.menu)
            XCTAssertTrue(close.exists && !chapterAction(farTitle).exists, app.debugDescription)
            let canceled = try await receipt()
            XCTAssertEqual(canceled.events.last(where: progress)?.ticks, anchor)
            XCTAssertFalse(canceled.events.contains { $0.event == "stop" })
            remote.press(.playPause)
            let resumed = try await wait("The first native Play/Pause after Chapters Back resumes the same item.") {
                $0.events.dropFirst(canceled.events.count).contains { progress($0) && $0.paused == false }
            }
            remote.press(.playPause)
            held = try await wait("The repeated native Play/Pause pauses the original item.") {
                $0.events.dropFirst(resumed.events.count).contains { progress($0) && $0.paused == true }
            }
        }

        let finalPreview = app.buttons["playback.chapterPreviews.2"].firstMatch
        if directPlay {
            let tabs = app.collectionViews["AVInfoMenuCollection"].cells
            let nativeChapters = tabs.matching(identifier: "Chapters")
            XCTAssertEqual(nativeChapters.count, 1, "Direct Play must retain its one built-in AVKit Chapters tab.")
            // After the existing Next action, Down moves from the transport to the scrubber and then to the native rail.
            remote.press(.down)
            remote.press(.down)
            let activeChapterTab = nativeChapters.firstMatch
            let deadline = ContinuousClock.now + .seconds(6)
            while activeChapterTab.frame.midY > app.frame.maxY * 0.8, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(140))
            }
            XCTAssertLessThan(activeChapterTab.frame.midY, app.frame.maxY * 0.8, app.debugDescription)
            for chapter in stock.chapters {
                let matches = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", chapter.name))
                XCTAssertTrue(matches.allElementsBoundByIndex.contains {
                    $0.frame.height > 0 && $0.frame.midY > 0 && $0.frame.midY < app.frame.maxY - 60
                }, "The built-in Chapters tab must display \(chapter.name).")
            }
            remote.press(.right)
            let captions = element("playback.captions.primary")
            XCTAssertTrue(captions.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.right)
            let method = element("playback.information.method")
            XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(method.value as? String, "Direct Play")
            let container = try XCTUnwrap(element("playback.information.container").value as? String)
            XCTAssertTrue(["MP4", "MOV"].contains(container))
            remote.press(.right)
            XCTAssertTrue(finalPreview.waitForExistence(timeout: 8), app.debugDescription)
        } else if let setting = stock.playbackInfoTab {
            let tabs = app.collectionViews["AVInfoMenuCollection"].cells
            let method = element("playback.information.method")
            let info = tabs.containing(.staticText, identifier: "Playback Info").firstMatch
            app.openTVExternalSubtitles(with: remote)
            XCTAssertTrue(tabs.containing(.staticText, identifier: "Chapter Previews").firstMatch.exists)
            XCTAssertEqual(info.exists, setting == "shown")
            XCTAssertFalse(app.buttons["playback.information.open"].exists)
            if setting == "hidden" {
                XCTAssertFalse(method.exists)
                remote.press(.menu)
            } else {
                XCTAssertEqual(tabs.containing(.staticText, identifier: "Playback Info").count, 1)
                let offeredAudio = element("playback.information.outputAudioCodec")
                for cycle in 1...2 {
                    openNativeTVContentTab("Playback Info", showing: method, in: app, remote: remote,
                                           restoredRow: cycle == 2 ? offeredAudio : nil)
                    if method.exists {
                        XCTAssertEqual(method.value as? String, "Server Stream")
                        XCTAssertEqual(element("playback.information.container").value as? String, "MKV")
                    }
                    if cycle == 1 {
                        // Form can retain offscreen rows while focus scrolls to the next diagnostic.
                        let visiblePane = app.frame.insetBy(dx: 0, dy: 44)
                        var visibleCodec: String?
                        for _ in 0..<28 {
                            if offeredAudio.exists, visiblePane.contains(offeredAudio.frame),
                               offeredAudio.frame.height > 0 {
                                visibleCodec = offeredAudio.value as? String
                                break
                            }
                            remote.press(.down)
                            try await Task.sleep(for: .milliseconds(250))
                        }
                        XCTAssertEqual(visibleCodec, "AAC",
                                       "The original HLS requested audio codec must remain visible and reachable by remote.")
                        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                        screenshot.name = "Authorized native Playback Info requested output"
                        screenshot.lifetime = .keepAlways
                        add(screenshot)
                    }
                    let diagnosticRow = method.exists ? method : offeredAudio
                    remote.press(.menu)
                    XCTAssertTrue(diagnosticRow.waitForNonExistence(timeout: 8), app.debugDescription)
                    XCTAssertTrue(close.exists && !method.exists && !offeredAudio.exists)
                    let afterBack = try await receipt()
                    let pauseTicks = try XCTUnwrap(held.events.last { progress($0) && $0.paused == true }?.ticks)
                    XCTAssertTrue(afterBack.events.dropFirst(held.events.count).filter(progress).allSatisfy {
                        $0.paused == true && abs(($0.ticks ?? 0) - pauseTicks) < 2_500_000
                    }, "One Back must keep the original paused source clock.")
                    remote.press(.playPause)
                    let openedPlayback = try await wait("Cycle \(cycle) must resume on the first bare Play/Pause after Info Back.") {
                        $0.events.dropFirst(afterBack.events.count).contains { progress($0) && $0.paused == false }
                    }
                    try await Task.sleep(for: .milliseconds(650))
                    remote.press(.playPause)
                    held = try await wait("Cycle \(cycle) must pause the original source again.") {
                        $0.events.dropFirst(openedPlayback.events.count).contains {
                            progress($0) && $0.paused == true && ($0.ticks ?? 0) > pauseTicks
                        }
                    }
                }
            }
        }

        if stock.chapterPreviews {
            if !directPlay, stock.playbackInfoTab == "shown" {
                openNativeTVContentTab("External Subtitles", showing: element("playback.captions.primary"),
                                       in: app, remote: remote)
                openNativeTVContentTab("Chapter Previews", showing: finalPreview, in: app, remote: remote)
            } else if !directPlay {
                app.openTVExternalSubtitles(with: remote)
            }
            let tabs = app.collectionViews["AVInfoMenuCollection"].firstMatch
            let subtitles = tabs.cells.containing(.staticText, identifier: "External Subtitles").firstMatch
            let previews = tabs.cells.containing(.staticText, identifier: "Chapter Previews").firstMatch
            XCTAssertTrue(subtitles.exists && previews.exists, "The native content bar must keep both tabs.")
            func focusedTab(_ tab: XCUIElement) -> Bool {
                tab.hasFocus || tab.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
            }
            for _ in 0..<3 where !focusedTab(subtitles) && !focusedTab(previews) && !finalPreview.exists { remote.press(.up) }
            for _ in 0..<3 where !focusedTab(previews) && !finalPreview.exists { remote.press(.right) }
            if !finalPreview.exists && focusedTab(previews) { remote.press(.select) }
            XCTAssertTrue(finalPreview.waitForExistence(timeout: 8), app.debugDescription)
            let relayPreview = app.buttons["playback.chapterPreviews.1"].firstMatch
            XCTAssertTrue(relayPreview.exists, app.debugDescription)
            _ = try await wait("The ordinary viewer must retrieve two distinctly tagged real stock preview images.") {
                $0.artworkRequests.contains { $0.index == 1 && $0.status == 200 && $0.authorized }
                    && $0.artworkRequests.contains { $0.index == 2 && $0.status == 200 && $0.authorized }
            }
            try await assertReadableChapterPreview(relayPreview, color: 1, title: stock.chapters[1].name, in: app)
            try await assertReadableChapterPreview(finalPreview, color: 2, title: farTitle, in: app)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "Authorized Apple TV Chapter Previews"
            shot.lifetime = .keepAlways
            add(shot)
            select(finalPreview, [.down, .right, .right, .down, .right])
        } else {
            openChapters()
            try await captureNeutralChapterMenu(named: "Native title-only Chapters before Select")
            select(chapterAction(farTitle), [.down, .down, .down, .down])
        }
        let jumped = try await wait("One chapter Select seeks to original source second 58 on the existing session.") {
            $0.events.dropFirst(held.events.count).contains {
                progress($0) && $0.paused == true && (chapterStart...chapterStart + 1_000_000).contains($0.ticks ?? 0)
            }
        }
        if stock.chapterPreviews {
            XCTAssertTrue(finalPreview.exists, "Jump keeps the same preview tab until Back.")
            remote.press(.menu)
            XCTAssertTrue(finalPreview.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        XCTAssertTrue(close.exists && !chapterAction(farTitle).exists, app.debugDescription)
        XCTAssertEqual(jumped.events.filter { $0.event == "start" }.count, 1)
        XCTAssertFalse(jumped.events.contains { $0.event == "stop" })

        let deliberateRange = (chapterStart - 105_000_000)...(chapterStart - 95_000_000)
        let resumeFloor = stock.scrubAfterChapter ? deliberateRange.lowerBound : chapterStart
        let movingAfterJump: Receipt
        if stock.scrubAfterChapter {
            if focused(chapters) { remote.press(.down) }
            remote.press(.left)
            try await Task.sleep(for: .milliseconds(550))
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Deliberate native paused seek after Chapters"
            attachment.lifetime = .keepAlways
            add(attachment)
            let staged = try await receipt()
            XCTAssertEqual(staged.events.last(where: progress)?.ticks, jumped.events.last(where: progress)?.ticks)
            remote.press(.select)
            movingAfterJump = try await wait("One native Select resumes ten seconds before the chapter.") {
                $0.events.dropFirst(staged.events.count).contains {
                    progress($0) && $0.paused == false && deliberateRange.contains($0.ticks ?? 0)
                }
            }
        } else {
            remote.press(.playPause)
            movingAfterJump = try await wait("The first bare Play/Pause after Chapter Select resumes the same source.") {
                $0.events.dropFirst(jumped.events.count).contains { progress($0) && $0.paused == false }
            }
        }
        let firstPlay = try XCTUnwrap(movingAfterJump.events.dropFirst(jumped.events.count).first {
            progress($0) && $0.paused == false
        })
        let firstPlayingTicks = try XCTUnwrap(firstPlay.ticks)
        if stock.scrubAfterChapter {
            XCTAssertTrue(deliberateRange.contains(firstPlayingTicks), "The deliberate native seek must take precedence.")
        } else {
            XCTAssertGreaterThanOrEqual(firstPlayingTicks, chapterStart,
                                        "First Play must use the selected chapter instead of the old paused scrub cursor.")
        }
        try await Task.sleep(for: .milliseconds(650))
        remote.press(.playPause)
        let pausedAfterJump = try await wait("The next bare Play/Pause pauses that original source.") {
            $0.events.dropFirst(movingAfterJump.events.count).contains { progress($0) && $0.paused == true }
        }
        let lastPaused = try XCTUnwrap(pausedAfterJump.events.last { progress($0) && $0.paused == true })
        XCTAssertGreaterThan(try XCTUnwrap(lastPaused.ticks), firstPlayingTicks,
                             "Real playback must advance from the first Play before the repeated native Pause.")

        for _ in 0..<3 where close.exists { remote.press(.menu) }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        let finished = try await wait("Close accepts exactly one Stop on the original authorized source.") {
            $0.events.contains { original($0) && $0.event == "stop" && $0.status == 204 }
        }
        let stops = finished.events.filter { $0.event == "stop" }
        XCTAssertEqual(stops.count, 1)
        XCTAssertEqual(try XCTUnwrap(stops.first).ticks, lastPaused.ticks)
        XCTAssertEqual(finished.events.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(finished.events.filter { $0.event == "negotiate" }.count, 1)
        if directPlay {
            XCTAssertTrue(finished.manifests.isEmpty)
            XCTAssertFalse(finished.events.contains {
                $0.event == "hls" || $0.event == "encoderRelease" || $0.method == "Transcode"
            })
            XCTAssertTrue(finished.events.contains {
                $0.event == "edl" && $0.authorized && $0.item == stock.item && $0.source == stock.source && $0.status == 200
            })
        }
        let artwork = finished.artworkRequests.sorted { $0.index < $1.index }
        if stock.chapterPreviews {
            XCTAssertEqual(artwork.map(\.index), Array(stock.chapters.indices))
            XCTAssertEqual(artwork.map(\.tag), stock.chapters.map(\.tag))
            XCTAssertTrue(artwork.allSatisfy { $0.item == stock.item && $0.status == 200 && $0.authorized })
        } else {
            XCTAssertTrue(artwork.isEmpty)
        }
        XCTAssertTrue(finished.events.dropFirst(jumped.events.count).filter(progress).allSatisfy {
            ($0.ticks ?? 0) >= resumeFloor
        }, "AVKit must never recommit the pre-chapter scrub position.")
    }

    private enum StockTVMovieWorkflow {
        case chapters, clickpad, playerButtons, playerZoom, favorite, cast

        var scenarios: Set<String> {
            switch self {
            case .chapters: ["chapters", "chapterless-close", "chapterless-finish"]
            case .clickpad: ["always", "controlsVisible", "controlsVisibleHold", "pausedOnly", "persisted"]
            case .playerButtons: ["speed-hidden", "speed-restored", "speed-configured-hidden"]
            case .playerZoom: ["zoom-hidden", "zoom-restored", "zoom-configured-hidden", "zoom-default"]
            case .favorite: ["favorite-toggle", "favorite-hidden", "favorite-settings", "favorite-refused", "favorite-stale"]
            case .cast: ["cast-cancel", "cast-select", "cast-refused", "cast-detached"]
            }
        }
    }

    @MainActor
    private func verifyStockJellyfinStandaloneMovie(_ workflow: StockTVMovieWorkflow) async throws {
        let clickpadPolicy = workflow == .clickpad
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = environment["MOONFIN_BROWSE_SEARCH_KEY"], let scenario = environment["MOONFIN_TV_STANDALONE_STEPS"],
              workflow.scenarios.contains(scenario),
              let item = environment["MOONFIN_TV_PLAYBACK_INFO_ITEM"], let source = environment["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let cut = environment["MOONFIN_TV_PLAYBACK_INFO_CUT"], !cut.isEmpty else {
            throw XCTSkip("Run with the disposable stock Jellyfin standalone Apple TV movie fixture.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable {
            struct Standalone: Decodable {
                let chapters: [Int64]
                let runtime: Int64
                let alternate: String
            }
            struct Favorite: Decodable {
                let kind: String
                let item: String
                let authorized: Bool
                let status: Int
            }
            let events: [Event]
            let standalone: Standalone
            let favoriteEvents: [Favorite]?
            struct Credit: Decodable {
                let id: String
                let role: String
                let name: String
                let personName: String
            }
            struct CastActivity: Decodable {
                let kind: String
                let id: String?
                let status: Int?
                let authorized: Bool?
                let stopAccepted: Bool?
            }
            let cast: [Credit]?
            let castEvents: [CastActivity]?
        }
        func fixtureRequest(_ path: String, method: String = "GET") async throws -> Data {
            var request = URLRequest(url: address.appending(path: "fixture/\(path)"))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func receipt() async throws -> Receipt {
            try await JSONDecoder().decode(Receipt.self, from: fixtureRequest("state"))
        }
        func waitFor(_ description: String, after count: Int = 0,
                     matching predicate: (Event) -> Bool) async throws -> (Event, [Event]) {
            let deadline = ContinuousClock.now + .seconds(19)
            var events = try await receipt().events
            while !events.dropFirst(count).contains(where: predicate) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(180))
                events = try await receipt().events
            }
            return (try XCTUnwrap(events.dropFirst(count).first(where: predicate), description), events)
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus || control.otherElements.firstMatch.exists && control.otherElements.firstMatch.hasFocus)
        }
        func focus(_ control: XCUIElement, moving directions: [XCUIRemote.Button]) {
            for direction in directions where !focused(control) { remote.press(direction) }
            XCTAssertTrue(focused(control), app.debugDescription)
        }
        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button]) {
            XCTAssertTrue(control.waitForExistence(timeout: 8), app.debugDescription)
            focus(control, moving: directions)
            remote.press(.select)
        }
        let opening: Int64 = 40_000_000
        let chapterOne: Int64 = 240_000_000
        let chapterTwo: Int64 = 580_000_000
        let initial = try await receipt()
        XCTAssertEqual(initial.standalone.chapters,
                       scenario == "chapters" || workflow != .chapters ? [0, chapterOne, chapterTwo] : [])
        XCTAssertNotEqual(initial.standalone.alternate, source)
        XCTAssertTrue(initial.events.isEmpty)
        app.launchArguments = ["-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        if clickpadPolicy && scenario != "persisted" {
            let mode = scenario == "controlsVisibleHold" ? "controlsVisible" : scenario
            app.launchArguments += ["-appleTvClickpadSeekMode", mode]
        }
        if scenario == "speed-configured-hidden" {
            app.launchArguments += ["-hiddenOsdButtonsTv", "favorite,speed,info"]
        }
        if scenario == "favorite-hidden" {
            app.launchArguments += ["-hiddenOsdButtonsTv", "future,favorite,guide"]
        }
        if scenario == "zoom-configured-hidden" {
            app.launchArguments += ["-hiddenOsdButtonsTv", "favorite,zoom,quality"]
        }
        app.launch()
        defer { app.terminate() }
        if scenario == "persisted" {
            func openClickpadSettings() {
                openStockPlaybackSetting(in: app, remote: remote, query: "Allow Clickpad Seeking",
                                         resultID: "clickpad-seeking")
            }
            func selected(_ value: String) {
                let choice = app.buttons[value].firstMatch
                XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(choice.isSelected, "The native Settings choice \(value) must remain selected.")
            }
            func choose(_ value: String) {
                let option = app.cells[value].firstMatch
                selectCaptionPaneControl(option, in: app, remote: remote, moving: [.down, .down, .up, .down])
                selected(value)
            }
            openClickpadSettings()
            selected("Always")
            choose("Only while paused")
            app.terminate()
            app.launch()
            openClickpadSettings()
            selected("Only while paused")
            choose("When controls are showing")
            app.terminate()
            app.launch()
        }
        if workflow == .playerButtons && scenario != "speed-configured-hidden" {
            func openPlayerButtons() {
                openStockPlaybackSetting(in: app, remote: remote, query: "Player Buttons", resultID: "player-buttons")
            }
            let setting = element("settings.playback.playerButtons.speed")
            func assertSpeedToggle(_ value: String) {
                XCTAssertTrue(setting.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertEqual(setting.value as? String, value, "Playback Speed's saved TV switch must show its current value.")
            }
            openPlayerButtons()
            assertSpeedToggle("1")
            selectCaptionPaneControl(setting, in: app, remote: remote, moving: [.down, .up, .down])
            assertSpeedToggle("0")
            app.terminate()
            app.launch()
            openPlayerButtons()
            assertSpeedToggle("0")
            if scenario == "speed-restored" {
                selectCaptionPaneControl(setting, in: app, remote: remote, moving: [.down, .up, .down])
                assertSpeedToggle("1")
            }
            app.terminate()
            app.launch()
        }
        if scenario == "favorite-settings" {
            func openButtons() {
                openStockPlaybackSetting(in: app, remote: remote, query: "Player Buttons", resultID: "player-buttons")
            }
            let toggle = element("settings.playback.playerButtons.favorite")
            openButtons()
            XCTAssertTrue(toggle.waitForExistence(timeout: 8), "Favorite must have a native Player Buttons switch.")
            XCTAssertEqual(toggle.value as? String, "1")
            selectCaptionPaneControl(toggle, in: app, remote: remote, moving: [.down, .down, .down, .down, .up, .down])
            XCTAssertEqual(toggle.value as? String, "0")
            app.terminate()
            app.launch()
            openButtons()
            XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(toggle.value as? String, "0")
            app.terminate()
            app.launch()
        }
        if workflow == .playerZoom && scenario != "zoom-default" {
            openStockPlaybackSetting(in: app, remote: remote, query: "Player Zoom Mode", resultID: "player-zoom-mode")
            XCTAssertTrue(app.buttons["Fit"].firstMatch.isSelected, "An ordinary new viewer starts with Fit.")
            selectCaptionPaneControl(app.cells["Stretch"].firstMatch, in: app, remote: remote, moving: [.down, .down, .down, .up])
            XCTAssertTrue(app.buttons["Stretch"].firstMatch.isSelected)
            app.terminate()
            app.launch()
            if scenario != "zoom-configured-hidden" {
                func openPlayerButtons() {
                    openStockPlaybackSetting(in: app, remote: remote, query: "Player Buttons", resultID: "player-buttons")
                }
                let setting = element("settings.playback.playerButtons.zoom")
                func assertZoomToggle(_ value: String) {
                    XCTAssertTrue(setting.waitForExistence(timeout: 8), app.debugDescription)
                    XCTAssertEqual(setting.value as? String, value, "The saved Zoom switch should persist through relaunch.")
                }
                openPlayerButtons()
                assertZoomToggle("1")
                selectCaptionPaneControl(setting, in: app, remote: remote, moving: [.down, .down, .down, .up, .down])
                assertZoomToggle("0")
                app.terminate()
                app.launch()
                openPlayerButtons()
                assertZoomToggle("0")
                if scenario == "zoom-restored" {
                    selectCaptionPaneControl(setting, in: app, remote: remote, moving: [.down, .down, .down, .up, .down])
                    assertZoomToggle("1")
                }
                app.terminate()
                app.launch()
            }
        }
        let featured = element("catalog.featured")
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        let title = "Playback Diagnostics Fixture"
        let card = featured.label.contains(title) && !featured.label.contains("Unplayed")
            ? featured : element("catalog.item.\(item)")
        select(card, moving: Array(repeating: .down, count: 7))
        let version = app.buttons["detail.version"].firstMatch
        select(version, moving: Array(repeating: .down, count: 7))
        let edition = app.buttons[cut].firstMatch
        select(edition, moving: Array(repeating: .down, count: 6))
        XCTAssertTrue(edition.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(version.value as? String, cut)
        let play = app.buttons["detail.play"].firstMatch
        select(play, moving: [.up, .left, .left, .up, .left, .down])

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)
        let (start, opened) = try await waitFor("Start the exact selected movie edition.") { $0.event == "start" }
        let active = try XCTUnwrap(start.session)
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.source, source)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.status, 204)
        XCTAssertEqual(start.ticks, opening)
        XCTAssertTrue(opened.contains { $0.event == "edl" && $0.source == source && $0.status == 200 && $0.authorized })
        func progress(_ report: Event) -> Bool {
            report.event == "progress" && report.item == item && report.source == source && report.session == active
                && report.authorized && report.status == 204
        }
        if clickpadPolicy {
            func transportHighlights(_ stage: String) throws -> Int {
                let screenshot = XCUIScreen.main.screenshot()
                let attachment = XCTAttachment(screenshot: screenshot)
                attachment.name = stage
                attachment.lifetime = .keepAlways
                add(attachment)
                let image = try XCTUnwrap(screenshot.image.cgImage)
                let crop = CGRect(x: 0, y: image.height * 3 / 5, width: image.width, height: image.height * 2 / 5)
                let strip = try XCTUnwrap(image.cropping(to: crop))
                let width = 240
                let height = 80
                var rgba = [UInt8](repeating: 0, count: width * height * 4)
                let rendered = rgba.withUnsafeMutableBytes { bytes -> Bool in
                    guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                    context.draw(strip, in: CGRect(x: 0, y: 0, width: width, height: height))
                    return true
                }
                XCTAssertTrue(rendered)
                return stride(from: 0, to: rgba.count, by: 4).filter {
                    rgba[$0] >= 215 && rgba[$0 + 1] >= 215 && rgba[$0 + 2] >= 215
                }.count
            }
            let (anchor, moving) = try await waitFor("The selected source must reach the clickpad sample while playing.") {
                progress($0) && $0.paused == false && ($0.ticks ?? 0) >= 125_000_000
            }
            let hidden = try transportHighlights("Selected stock source before the first clickpad press")
            XCTAssertLessThan(hidden, 20, "No native control should be visible over the plain test picture.")
            let anchorTicks = try XCTUnwrap(anchor.ticks)
            if scenario == "controlsVisibleHold" { remote.press(.left, forDuration: 1.2) }
            else { remote.press(.left) }
            if scenario == "always" {
                let (skip, _) = try await waitFor("Always allows the first horizontal press to skip.", after: moving.count) {
                    progress($0) && ($0.ticks ?? .max) < anchorTicks - 60_000_000
                }
                XCTAssertEqual(Double(anchorTicks - (skip.ticks ?? 0)) / 10_000_000, 10, accuracy: 1.5)
            }
            var revealed = try transportHighlights("Selected stock source just after the first clickpad press")
            var progression = moving
            if scenario != "always" {
                if revealed - hidden <= 35 {
                    try await Task.sleep(for: .seconds(2))
                    revealed = max(revealed, try transportHighlights("Native transport after the same clickpad press"))
                }
                XCTAssertGreaterThan(revealed - hidden, 35, "The first blocked press must visibly reveal native transport.")
                progression = try await receipt().events
                XCTAssertFalse(progression.dropFirst(moving.count).contains {
                    progress($0) && ($0.ticks ?? .max) < anchorTicks - 1_000_000
                }, "The blocked first press must not jump the original source clock.")
            }
            if ["controlsVisible", "controlsVisibleHold", "persisted"].contains(scenario) {
                remote.press(.left)
                let (seek, events) = try await waitFor("The next press must seek with native controls showing.",
                                                       after: progression.count) {
                    progress($0) && ($0.ticks ?? .max) < anchorTicks - 50_000_000
                }
                print("Clickpad native visible seek reached \(seek.ticks ?? 0) on the original source.")
                progression = events
            }
            if scenario == "pausedOnly" {
                remote.press(.left)
                try await Task.sleep(for: .milliseconds(400))
            }
            remote.press(.playPause)
            let (paused, reported) = try await waitFor("A native Play/Pause must pause once.", after: progression.count) {
                progress($0) && $0.paused == true
            }
            if scenario == "pausedOnly" {
                let pausedTicks = try XCTUnwrap(paused.ticks)
                XCTAssertGreaterThanOrEqual(pausedTicks, anchorTicks - 1_000_000,
                                            "An actual playing source must not seek, even with visible controls.")
                XCTAssertFalse(reported.dropFirst(moving.count).contains {
                    progress($0) && ($0.ticks ?? .max) < anchorTicks - 1_000_000
                })
                remote.press(.left)
                try await Task.sleep(for: .milliseconds(550))
                let stagedFrame = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                stagedFrame.name = "Native paused scrub preview before the deliberate Select"
                stagedFrame.lifetime = .keepAlways
                add(stagedFrame)
                let staged = try await receipt().events
                XCTAssertEqual(staged.last(where: progress)?.ticks, pausedTicks,
                               "The native paused preview should keep the old source clock until Select.")
                remote.press(.select)
                let (sought, committed) = try await waitFor("One Select must commit the permitted paused preview.",
                                                           after: staged.count) {
                    progress($0) && ($0.ticks ?? .max) < pausedTicks - 50_000_000
                }
                let destination = try XCTUnwrap(sought.ticks)
                XCTAssertEqual(Double(pausedTicks - destination) / 10_000_000, 10, accuracy: 1)
                print("Clickpad native paused preview committed \(pausedTicks) to \(destination) on the original source.")
                try await Task.sleep(for: .milliseconds(400))
                progression = try await receipt().events
                if progression.last(where: progress)?.paused == false {
                    remote.press(.playPause)
                    let (_, newPause) = try await waitFor("Native Play/Pause can pause again after the committed seek.",
                                                          after: committed.count) {
                        progress($0) && $0.paused == true
                    }
                    progression = newPause
                }
            } else {
                progression = reported
            }
            remote.press(.playPause)
            _ = try await waitFor("The first deliberate Play/Pause resumes the original source.", after: progression.count) {
                progress($0) && $0.paused == false
            }
            let screen = element("playback-screen")
            for _ in 0..<3 where screen.exists { remote.press(.menu) }
            XCTAssertTrue(screen.waitForNonExistence(timeout: 8), app.debugDescription)
            let (stop, stopped) = try await waitFor("Close sends one accepted Stop for the original source.") {
                $0.event == "stop" && $0.item == item && $0.source == source && $0.session == active && $0.status == 204
            }
            XCTAssertTrue(stop.authorized)
            XCTAssertEqual(stopped.filter { $0.event == "stop" }.count, 1)
            XCTAssertEqual(stopped.filter { $0.event == "start" }.count, 1)
            print("Clickpad \(scenario) native transport highlights \(hidden) to \(revealed); "
                  + "original source \(anchorTicks) to \(paused.ticks ?? 0).")
            return
        }
        let (_, moving) = try await waitFor("The selected EDL source must actually advance before pausing.") {
            progress($0) && $0.paused == false && ($0.ticks ?? 0) > opening + 8_000_000
        }
        remote.press(.playPause)
        let (originalPause, paused) = try await waitFor("Pause the exact original movie.", after: moving.count) {
            progress($0) && $0.paused == true
        }
        XCTAssertGreaterThan(try XCTUnwrap(originalPause.ticks), opening)
        XCTAssertLessThan(try XCTUnwrap(originalPause.ticks), chapterOne)

        let options = app.cells["Playback Options"].firstMatch
        let speed = app.cells["Playback Speed"].firstMatch
        let transport = [options, speed, app.cells["Playback Timeline"].firstMatch,
                         app.cells["Playback Info"].firstMatch, app.cells["Quality"].firstMatch,
                         app.cells["AVAudibleSettings"].firstMatch, app.cells["AVLegibleSettings"].firstMatch]
        let transportIndicator = workflow == .playerButtons && scenario != "speed-restored" ? options : speed
        func focusTransport(_ item: XCUIElement) {
            if !transportIndicator.exists { remote.press(.up) }
            XCTAssertTrue(transportIndicator.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)
            for direction in [XCUIRemote.Button.up, .up, .down, .up, .up] where !transport.contains(where: focused) {
                remote.press(direction)
            }
            for _ in 0..<7 where !focused(item) {
                guard let current = transport.first(where: focused) else { break }
                remote.press(current.frame.midX < item.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(item), app.debugDescription)
        }
        func openOptions() {
            focusTransport(options)
            remote.press(.select)
        }
        func openOptions(containing action: XCUIElement) {
            let timelineAction = app.cells.containing(.staticText, identifier: "Playback Timeline").firstMatch
            openOptions()
            if !action.waitForExistence(timeout: 3) && !timelineAction.exists {
                // Leave an AVKit transport level that opened without the actual menu rows.
                remote.press(.menu)
                XCTAssertTrue(transportIndicator.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
                openOptions()
            }
        }
        func invoke(_ title: String) {
            let actions = app.cells.containing(.staticText, identifier: title)
            openOptions(containing: actions.firstMatch)
            XCTAssertTrue(actions.firstMatch.waitForExistence(timeout: 8),
                          "Native Playback Options must offer the reference's \(title) on a standalone Jellyfin movie.")
            XCTAssertFalse(app.cells.containing(.staticText, identifier: "Playback Queue").firstMatch.exists)
            for direction in [XCUIRemote.Button.up, .up, .down, .down, .down, .down, .down, .down]
                where !actions.allElementsBoundByIndex.contains(where: \.hasFocus) {
                remote.press(direction)
            }
            XCTAssertTrue(actions.allElementsBoundByIndex.contains(where: \.hasFocus), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(actions.firstMatch.waitForNonExistence(timeout: 6), app.debugDescription)
        }
        func seek(_ action: String, to ticks: Int64, after preceding: [Event]) async throws -> [Event] {
            invoke(action)
            let (_, reports) = try await waitFor("One \(action) must seek to exact source ticks \(ticks).", after: preceding.count) {
                progress($0) && $0.paused == true && $0.ticks == ticks
            }
            XCTAssertTrue(close.exists, app.debugDescription)
            XCTAssertFalse(reports.contains { $0.event == "stop" })
            XCTAssertEqual(reports.filter { $0.event == "negotiate" }.count, 1)
            return reports
        }
        if workflow == .cast {
            let cast = try XCTUnwrap(initial.cast)
            XCTAssertEqual(cast.count, 2)
            XCTAssertNotEqual(cast[0].id, cast[1].id)
            XCTAssertEqual(cast[0].name, cast[1].name)
            XCTAssertNotEqual(cast[0].role, cast[1].role)
            let primary = app.buttons["playback.cast.person.\(cast[0].id)"].firstMatch
            let secondary = app.buttons["playback.cast.person.\(cast[1].id)"].firstMatch
            func openContentTab(_ title: String, showing content: XCUIElement) {
                let tabs = app.collectionViews["AVInfoMenuCollection"].cells
                if !speed.exists { remote.press(.up) }
                XCTAssertTrue(speed.waitForExistence(timeout: 8), app.debugDescription)
                for direction in [XCUIRemote.Button.down, .down, .up, .down, .up]
                    where !content.exists && !tabs.allElementsBoundByIndex.contains(where: focused) {
                    remote.press(direction)
                }
                let target = tabs.containing(.staticText, identifier: title).firstMatch
                XCTAssertTrue(target.waitForExistence(timeout: 8), "The exact playing Movie must expose the native \(title) tab.")
                for _ in 0..<6 where !content.exists && !focused(target) {
                    guard let focusedTab = tabs.allElementsBoundByIndex.first(where: focused) else { break }
                    remote.press(focusedTab.frame.midX < target.frame.midX ? .right : .left)
                }
                if !content.exists && focused(target) { remote.press(.select) }
                XCTAssertTrue(content.waitForExistence(timeout: 8), app.debugDescription)
            }
            func openCast() {
                openContentTab("Cast & Crew", showing: primary)
                XCTAssertTrue(secondary.exists)
                XCTAssertTrue(primary.label.contains(cast[0].name) && primary.label.contains(cast[0].role))
                XCTAssertTrue(secondary.label.contains(cast[1].name) && secondary.label.contains(cast[1].role))
            }
            func waitForCast(_ kind: String) async throws -> [Receipt.CastActivity] {
                let deadline = ContinuousClock.now + .seconds(13)
                var result = try await receipt().castEvents ?? []
                while !result.contains(where: { $0.kind == kind }), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(150))
                    result = try await receipt().castEvents ?? []
                }
                XCTAssertTrue(result.contains { $0.kind == kind }, kind)
                return result
            }
            openCast()
            let panel = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            panel.name = "Native Cast & Crew duplicate credits \(scenario)"
            panel.lifetime = .keepAlways
            add(panel)
            if scenario == "cast-cancel" {
                for direction in [XCUIRemote.Button.down, .right, .down, .right] where !focused(secondary) {
                    remote.press(direction)
                }
                XCTAssertTrue(focused(secondary), app.debugDescription)
                remote.press(.menu)
                XCTAssertTrue(primary.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
                let dismissed = try await receipt()
                XCTAssertTrue(dismissed.castEvents?.isEmpty ?? false)
                XCTAssertFalse(dismissed.events.contains { $0.event == "stop" })
                XCTAssertEqual(dismissed.events.last(where: progress)?.ticks, originalPause.ticks)
                remote.press(.playPause)
                let (_, resumed) = try await waitFor("The first Play/Pause after native Cast Back resumes the same source.",
                                                     after: dismissed.events.count) {
                    progress($0) && $0.paused == false && ($0.ticks ?? 0) >= (originalPause.ticks ?? 0)
                }
                remote.press(.playPause)
                let (_, held) = try await waitFor("Repeated native Play/Pause pauses the original movie.", after: resumed.count) {
                    progress($0) && $0.paused == true
                }
                let subtitles = element("playback.captions.primary")
                openContentTab("External Subtitles", showing: subtitles)
                XCTAssertTrue(subtitles.waitForExistence(timeout: 8), app.debugDescription)
                remote.press(.menu)
                XCTAssertTrue(subtitles.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
                remote.press(.playPause)
                let (_, resumedAfterSubtitles) = try await waitFor("External Subtitles still returns the first native Play/Pause.",
                                                                    after: held.count) {
                    progress($0) && $0.paused == false
                }
                remote.press(.playPause)
                let (_, heldAfterSubtitles) = try await waitFor("Native Play/Pause still returns to the same paused movie.",
                                                                 after: resumedAfterSubtitles.count) {
                    progress($0) && $0.paused == true
                }
                openCast()
                remote.press(.menu)
                XCTAssertTrue(primary.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
                _ = try await seek("Next", to: chapterOne, after: heldAfterSubtitles)
                for _ in 0..<3 where close.exists { remote.press(.menu) }
                XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
                let (_, closed) = try await waitFor("Close leaves one exact original Stop.") {
                    $0.event == "stop" && $0.session == active && $0.status == 204
                }
                XCTAssertEqual(closed.filter { $0.event == "negotiate" }.count, 1)
                XCTAssertEqual(closed.filter { $0.event == "stop" }.count, 1)
                return
            }
            selectCaptionPaneControl(secondary, in: app, remote: remote, moving: [.down, .right, .down, .right])
            let pending = try await waitForCast("stopPending")
            XCTAssertEqual(pending.map(\.kind), ["stopPending"])
            if scenario == "cast-refused" {
                let error = element("playback.cast.stopRefused")
                XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
                let (_, refused) = try await waitFor("Jellyfin refused the exact old Stop.") {
                    $0.event == "stop" && $0.session == active && $0.status == 409
                }
                XCTAssertTrue(close.exists && secondary.exists)
                let outcome = try await receipt()
                XCTAssertEqual(outcome.castEvents?.map(\.kind), ["stopPending"])
                remote.press(.menu)
                XCTAssertTrue(primary.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
                invoke("Next")
                _ = try await waitFor("After refusal, native Next seeks the same movie.", after: refused.count) {
                    progress($0) && $0.paused == true && $0.ticks == chapterOne
                }
                for _ in 0..<3 where close.exists { remote.press(.menu) }
                XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
                _ = try await waitFor("The deliberate Close accepts current Stop after refusal.") {
                    $0.event == "stop" && $0.session == active && $0.status == 204
                }
                let final = try await receipt()
                XCTAssertEqual(final.castEvents?.map(\.kind), ["stopPending"])
                XCTAssertEqual(final.events.filter { $0.event == "stop" }.map(\.status), [409, 204])
                return
            }
            if scenario == "cast-detached" {
                let pendingClose = app.buttons["playback.cast.closePlayer"].firstMatch
                selectCaptionPaneControl(pendingClose, in: app, remote: remote, moving: [.up, .up, .left, .right, .down])
                XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
            } else {
                XCTAssertTrue(close.exists)
            }
            _ = try await fixtureRequest("release", method: "POST")
            if scenario == "cast-detached" {
                let (_, outcome) = try await waitFor("The held original Stop completes after deliberate Close.") {
                    $0.event == "stop" && $0.session == active && $0.status == 204
                }
                XCTAssertEqual(outcome.filter { $0.event == "stop" }.count, 1)
                try await Task.sleep(for: .milliseconds(450))
                let final = try await receipt()
                XCTAssertEqual(final.castEvents?.map(\.kind), ["stopPending"])
                XCTAssertEqual(final.events.filter { $0.event == "stop" }.count, 1)
                return
            }
            XCTAssertTrue(close.waitForNonExistence(timeout: 12), app.debugDescription)
            let openedPerson = try await waitForCast("person")
            XCTAssertEqual(openedPerson.map(\.kind), ["stopPending", "person"])
            XCTAssertEqual(openedPerson.last?.id, cast[1].id)
            XCTAssertEqual(openedPerson.last?.authorized, true)
            XCTAssertEqual(openedPerson.last?.stopAccepted, true)
            XCTAssertEqual(openedPerson.last?.status, 200)
            XCTAssertTrue(app.staticTexts[cast[1].personName].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertFalse(app.staticTexts[cast[0].personName].firstMatch.exists)
            let closed = try await receipt()
            let stops = closed.events.filter { $0.event == "stop" }
            XCTAssertEqual(stops.count, 1)
            let oldStop = try XCTUnwrap(stops.first)
            XCTAssertEqual(oldStop.session, active)
            XCTAssertEqual(oldStop.status, 204)
            XCTAssertEqual(oldStop.ticks, originalPause.ticks)
            XCTAssertEqual(closed.events.filter { $0.event == "start" }.count, 1)
            return
        }
        if workflow == .favorite {
            struct FavoriteState: Decodable, Equatable { let viewer: Bool; let peer: Bool }
            func stock() async throws -> FavoriteState {
                try await JSONDecoder().decode(FavoriteState.self, from: fixtureRequest("favorite/stock"))
            }
            func assertStock(_ favorite: Bool) async throws {
                let observed = try await stock()
                XCTAssertEqual(observed, FavoriteState(viewer: favorite, peer: true))
            }
            func eventually(_ kinds: [String]) async throws -> [Receipt.Favorite] {
                let deadline = ContinuousClock.now + .seconds(12)
                var events = try await receipt().favoriteEvents ?? []
                while events.count < kinds.count, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(160))
                    events = try await receipt().favoriteEvents ?? []
                }
                XCTAssertEqual(events.map(\.kind), kinds)
                XCTAssertTrue(events.allSatisfy { $0.authorized && $0.item == item })
                return events
            }
            let addTitle = "Add to Favorites"
            let removeTitle = "Remove from Favorites"
            let add = app.cells.containing(.staticText, identifier: addTitle).firstMatch
            let remove = app.cells.containing(.staticText, identifier: removeTitle).firstMatch
            let next = app.cells.containing(.staticText, identifier: "Next").firstMatch
            _ = try await fixtureRequest("favorite/arm", method: "POST")
            try await assertStock(false)
            openOptions(containing: next)
            XCTAssertTrue(next.waitForExistence(timeout: 8), app.debugDescription)
            let menu = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            menu.name = "Native Playback Options \(scenario)"
            menu.lifetime = .keepAlways
            self.add(menu)
            let hides = scenario == "favorite-hidden" || scenario == "favorite-settings"
            if hides {
                XCTAssertFalse(add.exists || remove.exists)
            } else {
                XCTAssertTrue(add.exists, "The exact Jellyfin Movie needs its native Favorite action.")
                XCTAssertFalse(remove.exists)
                for _ in 0..<9 where !focused(add) { remote.press(.down) }
                XCTAssertTrue(focused(add), app.debugDescription)
            }
            _ = try await eventually([])
            remote.press(.menu)
            XCTAssertTrue(next.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
            _ = try await eventually([])
            var preceding = paused
            if !hides {
                invoke(addTitle)
                if scenario == "favorite-stale" {
                    _ = try await eventually(["readHeld"])
                    for _ in 0..<3 where close.exists { remote.press(.menu) }
                    XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
                    _ = try await waitFor("Closing confirms the original authorized session while its Favorite read is held.") {
                        $0.event == "stop" && $0.session == active && $0.status == 204
                    }
                    _ = try await fixtureRequest("release", method: "POST")
                    let released = try await eventually(["readHeld", "read"])
                    XCTAssertEqual(released.map(\.status), [0, 200])
                    try await Task.sleep(for: .milliseconds(350))
                    let stale = try await receipt()
                    XCTAssertEqual(stale.favoriteEvents?.map(\.kind), ["readHeld", "read"])
                    XCTAssertEqual(stale.events.filter { $0.event == "stop" }.count, 1)
                    try await assertStock(false)
                    return
                }
                if scenario == "favorite-refused" {
                    let refused = try await eventually(["read", "favorite"])
                    XCTAssertEqual(refused.map(\.status), [200, 409])
                    try await assertStock(false)
                    openOptions(containing: add)
                    XCTAssertTrue(add.waitForExistence(timeout: 8), app.debugDescription)
                    XCTAssertFalse(remove.exists)
                    remote.press(.menu)
                } else {
                    let selected = try await eventually(["read", "favorite", "read"])
                    XCTAssertTrue(selected.allSatisfy { (200..<300).contains($0.status) })
                    try await assertStock(true)
                    invoke(removeTitle)
                    let removed = try await eventually(["read", "favorite", "read", "read", "unfavorite", "read"])
                    XCTAssertTrue(removed.allSatisfy { (200..<300).contains($0.status) })
                    try await assertStock(false)
                    openOptions(containing: add)
                    XCTAssertTrue(add.waitForExistence(timeout: 8), app.debugDescription)
                    XCTAssertFalse(remove.exists)
                    remote.press(.menu)
                }
                preceding = try await receipt().events
            }
            let unchanged = try XCTUnwrap(preceding.last(where: progress))
            XCTAssertEqual(unchanged.ticks, originalPause.ticks)
            XCTAssertEqual(unchanged.paused, true)
            let atChapter = try await seek("Next", to: chapterOne, after: preceding)
            remote.press(.playPause)
            let (_, resumed) = try await waitFor("Native Play/Pause resumes the same edition.", after: atChapter.count) {
                progress($0) && $0.paused == false && ($0.ticks ?? 0) > chapterOne
            }
            remote.press(.playPause)
            _ = try await waitFor("The next native Play/Pause pauses the same edition.", after: resumed.count) {
                progress($0) && $0.paused == true
            }
            for _ in 0..<3 where close.exists { remote.press(.menu) }
            XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
            let (_, closed) = try await waitFor("The exact original playback session accepts its single Stop.") {
                $0.event == "stop" && $0.session == active && $0.item == item && $0.source == source
                    && $0.authorized && $0.status == 204
            }
            XCTAssertEqual(closed.filter { $0.event == "start" }.count, 1)
            XCTAssertEqual(closed.filter { $0.event == "stop" }.count, 1)
            XCTAssertEqual(closed.filter { $0.event == "negotiate" }.count, 1)
            XCTAssertFalse(closed.contains { $0.event == "hls" })
            if hides {
                _ = try await eventually([])
            } else if scenario == "favorite-refused" {
                _ = try await eventually(["read", "favorite"])
            } else {
                _ = try await eventually(["read", "favorite", "read", "read", "unfavorite", "read"])
            }
            return
        }
        if workflow == .playerZoom {
            let startsWithFit = scenario == "zoom-default"
            let showsZoom = startsWithFit || scenario == "zoom-restored"
            let startingMode: StockVideoFraming = startsWithFit ? .fit : .stretch
            try measureStockVideoFraming("saved \(scenario)", mode: startingMode, in: app, preservesCaptions: false)
            let next = app.cells.containing(.staticText, identifier: "Next").firstMatch
            let zoom = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Zoom Mode")).firstMatch
            openOptions(containing: next)
            XCTAssertTrue(next.waitForExistence(timeout: 8), app.debugDescription)
            let proof = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            proof.name = "Native Playback Options with saved \(scenario)"
            proof.lifetime = .keepAlways
            add(proof)
            XCTAssertEqual(zoom.exists, showsZoom, "The saved visibility must control only the native Zoom action.")
            XCTAssertTrue(speed.exists)
            if showsZoom {
                selectCaptionPaneControl(zoom, in: app, remote: remote, moving: Array(repeating: .down, count: 6))
                XCTAssertTrue(zoom.waitForNonExistence(timeout: 8))
                try measureStockVideoFraming("native Zoom selection", mode: startsWithFit ? .zoomToFill : .fit,
                                             in: app, preservesCaptions: false)
                if !startsWithFit {
                    selectStockVideoZoom(in: app, remote: remote) { focusTransport(options) }
                    try measureStockVideoFraming("next native Zoom selection", mode: .zoomToFill,
                                                 in: app, preservesCaptions: false)
                }
            } else {
                remote.press(.menu)
                XCTAssertTrue(next.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
                try measureStockVideoFraming("saved Stretch with Zoom hidden", mode: .stretch,
                                             in: app, preservesCaptions: false)
            }
            let framed = try await receipt().events
            let framedTicks = try XCTUnwrap(framed.last(where: progress)?.ticks)
            let pauseTicks = try XCTUnwrap(originalPause.ticks)
            XCTAssertLessThanOrEqual(abs(framedTicks - pauseTicks), 2_500_000)
            XCTAssertEqual(framed.last(where: progress)?.paused, true)
            XCTAssertFalse(framed.contains { $0.event == "stop" || $0.event == "hls" })
            let chapter = try await seek("Next", to: chapterOne, after: framed)
            remote.press(.playPause)
            let (_, playing) = try await waitFor("The native Play/Pause resumes the exact chapter after Zoom.", after: chapter.count) {
                progress($0) && $0.paused == false && ($0.ticks ?? 0) > chapterOne + 5_000_000
            }
            remote.press(.playPause)
            let (held, _) = try await waitFor("Native Play/Pause remains responsive.", after: playing.count) {
                progress($0) && $0.paused == true
            }
            let screen = element("playback-screen")
            for _ in 0..<3 where screen.exists { remote.press(.menu) }
            XCTAssertTrue(screen.waitForNonExistence(timeout: 8), app.debugDescription)
            let (stop, closed) = try await waitFor("The exact original session accepts one Stop.") {
                $0.event == "stop" && $0.item == item && $0.source == source && $0.session == active && $0.authorized && $0.status == 204
            }
            let stopTicks = try XCTUnwrap(stop.ticks)
            let heldTicks = try XCTUnwrap(held.ticks)
            XCTAssertLessThanOrEqual(abs(stopTicks - heldTicks), 2_500_000)
            XCTAssertEqual(closed.filter { $0.event == "start" }.count, 1)
            XCTAssertEqual(closed.filter { $0.event == "stop" }.count, 1)
            XCTAssertEqual(closed.filter { $0.event == "negotiate" }.count, 1)
            if showsZoom {
                XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
                remote.press(.menu)
                openStockPlaybackSetting(in: app, remote: remote, query: "Player Zoom Mode", resultID: "player-zoom-mode")
                let saved = app.buttons[startsWithFit ? "Fit" : "Stretch"].firstMatch
                XCTAssertTrue(saved.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(saved.isSelected, "The native session’s Zoom cycle must preserve the saved setting.")
            }
            return
        }
        if workflow == .playerButtons {
            focusTransport(options)
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Visible native AVKit transport with saved \(scenario) preference"
            attachment.lifetime = .keepAlways
            add(attachment)
            XCTAssertEqual(speed.exists, scenario == "speed-restored",
                           "The saved choice must control the visible native Playback Speed item.")
            let firstChapter = try await seek("Next", to: chapterOne, after: paused)
            let chapter = try await seek("Next", to: chapterTwo, after: firstChapter)
            if scenario == "speed-restored" {
                focusTransport(speed)
                remote.press(.select)
                let rate = app.cells["2×"].firstMatch
                selectCaptionPaneControl(rate, in: app, remote: remote, moving: Array(repeating: .down, count: 7))
                if !rate.waitForNonExistence(timeout: 3) {
                    remote.press(.menu)
                    XCTAssertTrue(rate.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
                }
                let unchanged = try await receipt().events
                XCTAssertEqual(unchanged.last(where: progress)?.ticks, chapterTwo)
            }
            remote.press(.playPause)
            let (resumed, playing) = try await waitFor("One native Play/Pause resumes the same selected chapter.", after: chapter.count) {
                progress($0) && $0.paused == false
            }
            let firstSample = ContinuousClock.now
            let (later, advanced) = try await waitFor("The exact original source must advance with native controls working.",
                                                     after: playing.count) {
                progress($0) && $0.paused == false && ($0.ticks ?? 0) >= chapterTwo + 80_000_000
            }
            let elapsed = firstSample.duration(to: .now).components
            let wallSeconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            let laterTicks = try XCTUnwrap(later.ticks)
            let resumedTicks = try XCTUnwrap(resumed.ticks)
            let delta = Double(laterTicks - resumedTicks) / 10_000_000
            let measuredRate = delta / wallSeconds
            XCTAssertEqual(measuredRate, scenario == "speed-restored" ? 2 : 1, accuracy: 0.45)
            print("Player Buttons \(scenario) measured playback rate \(measuredRate).")
            remote.press(.playPause)
            _ = try await waitFor("The next native Play/Pause still pauses the same source.", after: advanced.count) {
                progress($0) && $0.paused == true
            }
            let screen = element("playback-screen")
            for _ in 0..<3 where screen.exists { remote.press(.menu) }
            XCTAssertTrue(screen.waitForNonExistence(timeout: 8), app.debugDescription)
            let (_, closed) = try await waitFor("One accepted Stop retires the original playback session.") {
                $0.event == "stop" && $0.item == item && $0.source == source && $0.session == active && $0.authorized && $0.status == 204
            }
            XCTAssertEqual(closed.filter { $0.event == "start" }.count, 1)
            XCTAssertEqual(closed.filter { $0.event == "stop" }.count, 1)
            return
        }
        if scenario == "chapters" {
            let first = try await seek("Next", to: chapterOne, after: paused)
            remote.press(.playPause)
            let (_, clearingChapter) = try await waitFor("Play must advance more than three seconds into this chapter.", after: first.count) {
                progress($0) && $0.paused == false && ($0.ticks ?? 0) > chapterOne + 30_000_000
            }
            remote.press(.playPause)
            let (pastGrace, inChapter) = try await waitFor("Pause inside the current chapter after its grace.", after: clearingChapter.count) {
                progress($0) && $0.paused == true
            }
            XCTAssertLessThan(try XCTUnwrap(pastGrace.ticks), chapterTwo)
            let atStart = try await seek("Previous", to: chapterOne, after: inChapter)
            let atOpening = try await seek("Previous", to: opening, after: atStart)
            let chapterAgain = try await seek("Next", to: chapterOne, after: atOpening)
            let last = try await seek("Next", to: chapterTwo, after: chapterAgain)
            let earlier = try await seek("Previous", to: chapterOne, after: last)
            _ = try await seek("Next", to: chapterTwo, after: earlier)
        } else {
            _ = try await seek("Previous", to: opening, after: paused)
        }

        if scenario != "chapterless-close" {
            invoke("Next")
            XCTAssertTrue(app.buttons["Play Again"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            let (end, _) = try await waitFor("No later movie or chapter means ordinary completion at the exact source runtime.") {
                $0.event == "stop" && $0.session == active
            }
            XCTAssertEqual(end.ticks, initial.standalone.runtime)
            XCTAssertEqual(end.status, 204)
        }
        let transportWasVisible = speed.exists
        remote.press(.menu)
        if transportWasVisible && close.exists {
            XCTAssertTrue(speed.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
            remote.press(.menu)
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch.waitForExistence(timeout: 8),
                      app.debugDescription)
        XCTAssertEqual(version.value as? String, cut)
        let playFocused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(play) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [playFocused], timeout: 8), .completed, app.debugDescription)

        let (stop, finished) = try await waitFor("One exact authorized Stop must close the original movie.") { $0.event == "stop" }
        XCTAssertEqual(stop.session, active)
        XCTAssertEqual(stop.source, source)
        XCTAssertEqual(stop.status, 204)
        XCTAssertEqual(stop.ticks, scenario == "chapterless-close" ? opening : initial.standalone.runtime)
        XCTAssertEqual(finished.filter { $0.event == "stop" }.count, 1)
        XCTAssertEqual(finished.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(finished.filter { $0.event == "negotiate" }.count, 1)
        XCTAssertTrue(finished.contains { $0.event == "stream" && $0.authorized && [200, 206].contains($0.status) })
        XCTAssertFalse(finished.contains { $0.event == "hls" })
        func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(finished.allSatisfy {
            normalized($0.item) == normalized(item) && ($0.source == nil || $0.source.map(normalized) == normalized(source))
                && $0.authorized
        }, "No decoy title, alternate edition, or unauthorized playback request may be sent.")
    }

    @MainActor
    func testStockJellyfinRemotePlayPauseReturnsFromPlayerSheet() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let item = environment["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = environment["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let cut = environment["MOONFIN_TV_PLAYBACK_INFO_CUT"], !cut.isEmpty,
              let scenario = environment["MOONFIN_TV_PLAYER_SHEET"],
              ["subtitles-paused", "subtitles-moving", "subtitles-delay-paused", "subtitles-pgs-paused",
               "subtitles-size-paused", "subtitles-offset-paused", "subtitles-colors-paused", "subtitles-secondary-colors-paused",
               "subtitles-secondary-size-paused", "subtitles-secondary-spacing-paused", "subtitles-secondary-timing-paused", "framing-paused",
               "framing-relaunch-paused", "timeline-paused", "timeline-moving"].contains(scenario) else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV player-sheet fixture.")
        }
        continueAfterFailure = false
        let beginsPaused = scenario.hasSuffix("-paused")
        let testsPrimaryDelay = scenario == "subtitles-delay-paused"
        let testsPrimarySize = scenario == "subtitles-size-paused"
        let testsPrimaryOffset = scenario == "subtitles-offset-paused"
        let testsPrimaryColors = scenario == "subtitles-colors-paused"
        let testsSecondaryColors = scenario == "subtitles-secondary-colors-paused"
        let testsSecondarySize = scenario == "subtitles-secondary-size-paused"
        let testsSecondaryTiming = scenario == "subtitles-secondary-timing-paused"
        let testsSecondarySpacing = scenario == "subtitles-secondary-spacing-paused"
        let testsScopedSecondaryAppearance = testsSecondaryColors || testsSecondarySize || testsSecondarySpacing
        let testsFramingRelaunch = scenario == "framing-relaunch-paused"
        let testsFraming = scenario == "framing-paused" || testsFramingRelaunch
        let testsPrimaryText = testsPrimaryDelay || testsSecondaryTiming || testsPrimarySize || testsPrimaryOffset
            || testsPrimaryColors || testsScopedSecondaryAppearance || testsFraming
        let testsExternalPGS = scenario == "subtitles-pgs-paused"
        var exactBitmapIndex: Int?
        var exactSecondaryIndex: Int?
        if testsExternalPGS {
            struct Tracks: Decodable {
                let bitmap: Int
                let secondary: Int
            }
            let data = Data(try XCTUnwrap(environment["MOONFIN_TV_EXTERNAL_PGS_TRACKS"]).utf8)
            let stock = try JSONDecoder().decode(Tracks.self, from: data)
            exactBitmapIndex = stock.bitmap
            exactSecondaryIndex = stock.secondary
        }
        let expectsFirstPressLoss = environment["MOONFIN_TV_PLAYER_SHEET_EXPECT_FIRST_PRESS_LOSS"] == "1"
        let sheetTitle = testsFraming ? "Playback Options" : scenario.hasPrefix("subtitles-") ? "External Subtitles" : "Playback Timeline"
        struct Receipt: Decodable { let events: [Event] }
        func events() async throws -> [Event] {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func waitForReports(after count: Int, matching predicate: (Event) -> Bool) async throws -> [Event] {
            let deadline = ContinuousClock.now + .seconds(15)
            var ledger = try await events()
            while !ledger.dropFirst(count).contains(where: predicate), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                ledger = try await events()
            }
            return ledger
        }
        func waitForEvent(after count: Int = 0, message: String,
                          matching predicate: (Event) -> Bool) async throws -> (Event, [Event]) {
            let reports = try await waitForReports(after: count, matching: predicate)
            return (try XCTUnwrap(reports.dropFirst(count).first(where: predicate), message), reports)
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus || control.otherElements.firstMatch.exists && control.otherElements.firstMatch.hasFocus)
        }
        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button]) {
            XCTAssertTrue(control.waitForExistence(timeout: 8), app.debugDescription)
            for direction in directions where !focused(control) { remote.press(direction) }
            XCTAssertTrue(focused(control), app.debugDescription)
            remote.press(.select)
        }
        let options = app.cells["Playback Options"].firstMatch
        let speed = app.cells["Playback Speed"].firstMatch
        let controls = [options, speed, app.cells["Playback Timeline"].firstMatch,
                        app.cells["Playback Info"].firstMatch, app.cells["Quality"].firstMatch,
                        app.cells["AVAudibleSettings"].firstMatch, app.cells["AVLegibleSettings"].firstMatch]
        func focusTransport(_ control: XCUIElement) {
            for direction in [XCUIRemote.Button.up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(direction)
            }
            XCTAssertTrue(control.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<8 where !focused(control) {
                guard let current = controls.first(where: focused) else { break }
                remote.press(current.frame.midX < control.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(control), app.debugDescription)
        }

        app.launchArguments = ["-resumePlayback", testsFramingRelaunch || testsScopedSecondaryAppearance ? "NO" : "YES",
                               "-applyEDL", "YES", "-maximumBitrate", "0"]
        if testsPrimaryText || testsExternalPGS {
            app.launchArguments += ["-tvJellyfinSecondarySubtitlesEnabled", "YES"]
        }
        app.launch()
        defer { app.terminate() }
        if testsPrimaryColors { try prepareCaptionColorsForStockViewer(in: app, remote: remote, address: address, environment: environment) }
        let featured = element("catalog.featured")
        let version = app.buttons["detail.version"].firstMatch
        let captionFixtureLibraryID = testsSecondarySpacing || testsSecondaryTiming
            ? try XCTUnwrap(environment["MOONFIN_BROWSE_SEARCH_OWNED"]) : nil
        func playSelectedEdition(fromHome: Bool = true) {
            if fromHome {
                if let captionFixtureLibraryID {
                    let home = element("Home")
                    let libraries = element("Libraries")
                    XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
                    for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
                    if !libraries.hasFocus { remote.press(.right) }
                    let library = element("catalog.library.\(captionFixtureLibraryID)")
                    if !library.waitForExistence(timeout: 2) { remote.press(.select) }
                    selectCaptionPaneControl(library, in: app, remote: remote, moving: [.down, .down, .up, .up, .down])
                    selectCaptionPaneControl(element("catalog.item.\(item)"), in: app, remote: remote,
                                             moving: [.down, .down, .right, .left, .left, .down, .up])
                } else {
                    XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
                    let card = featured.label.contains("Playback Diagnostics Fixture") && !featured.label.contains("Unplayed")
                        ? featured : element("catalog.item.\(item)")
                    select(card, moving: Array(repeating: .down, count: 7))
                }
                select(version, moving: Array(repeating: .down, count: 7))
                let selectedCut = app.buttons[cut].firstMatch
                select(selectedCut, moving: Array(repeating: .down, count: 6))
                XCTAssertTrue(selectedCut.waitForNonExistence(timeout: 8), app.debugDescription)
            }
            XCTAssertEqual(version.value as? String, cut)
            select(app.buttons["detail.play"].firstMatch, moving: [.up, .left, .left, .up, .left, .down])
        }
        playSelectedEdition()

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)
        let (start, initial) = try await waitForEvent(message: "Stock Jellyfin must start the selected edition.") { $0.event == "start" }
        let session = try XCTUnwrap(start.session)
        let initialTicks = try XCTUnwrap(start.ticks)
        XCTAssertEqual(start.source, source)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.status, 204)
        XCTAssertEqual(Double(initialTicks) / 10_000_000, testsPrimaryText || testsExternalPGS ? 8 : 4, accuracy: 0.7)
        XCTAssertTrue(initial.contains { $0.event == "edl" && $0.source == source && $0.status == 200 })
        func progress(_ report: Event, paused: Bool) -> Bool {
            report.event == "progress" && report.session == session && report.source == source && report.paused == paused
        }

        let (moving, movingLedger) = try await waitForEvent(message: "The original AVKit source must advance before this test.") {
            progress($0, paused: false) && ($0.ticks ?? 0) > initialTicks + 10_000_000
        }
        let originalPosition: Event
        if beginsPaused {
            remote.press(.playPause)
            let (paused, _) = try await waitForEvent(after: movingLedger.count, message: "The original source must actually be paused.") {
                progress($0, paused: true)
            }
            originalPosition = paused
        } else {
            originalPosition = moving
        }
        let originalTicks = try XCTUnwrap(originalPosition.ticks)
        let testsSubtitles = testsFraming || scenario.hasPrefix("subtitles-")
        if testsSubtitles {
            app.openTVExternalSubtitles(with: remote)
        } else {
            focusTransport(options)
            remote.press(.select)
            let actions = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", sheetTitle))
            XCTAssertTrue(actions.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            func actionFocused() -> Bool { actions.allElementsBoundByIndex.contains(where: focused) }
            let menuDirections = Array(repeating: XCUIRemote.Button.up, count: 4) + Array(repeating: .down, count: 4)
            for direction in menuDirections where !actionFocused() { remote.press(direction) }
            XCTAssertTrue(actionFocused(), app.debugDescription)
            remote.press(.select)
        }
        let sheetContent = element(testsSubtitles ? "playback.captions.primary" : "playback.timeline.elapsed")
        XCTAssertTrue(sheetContent.waitForExistence(timeout: 8), app.debugDescription)
        var exactTextIndexes: [Int]?
        var raisedVideoPosition: (primary: Double, secondary: Double)?
        var relativeSizeSamples: (initial: StockDualGlyphs, final: StockDualGlyphs)?
        var originalViewerSpacing: StockCaptionSpacing?
        if testsPrimaryText {
            let encoded = try XCTUnwrap(environment["MOONFIN_TV_PRIMARY_TEXT_TRACKS"])
            let tracks = try JSONDecoder().decode([String: Int].self, from: Data(encoded.utf8))
            let primary = try XCTUnwrap(tracks["primary"])
            let secondary = try XCTUnwrap(tracks["secondary"])
            let bitmap = try XCTUnwrap(tracks["bitmap"])
            func requireSubtitle(_ index: Int) async throws {
                _ = try await waitForEvent(message: "Read the authorized subtitle from the exact playing edition.") {
                    $0.event == "subtitle" && $0.subtitleIndex == index && $0.authorized && $0.status == 200
                }
            }
            if testsPrimaryDelay {
                try await verifyPrimarySubtitleDelay(in: app, remote: remote, originalTicks: originalTicks,
                                                     primaryIndex: primary, secondaryIndex: secondary,
                                                     requireSubtitle: requireSubtitle)
            } else if testsSecondaryTiming {
                try await selectPrimaryCaptionPair(in: app, remote: remote, primaryIndex: primary,
                                                   secondaryIndex: secondary, requireSubtitle: requireSubtitle)
                try verifyStockSecondaryTiming(in: app, remote: remote, originalTicks: originalTicks)
            } else {
                XCTAssertTrue((155_000_000..<235_000_000).contains(originalTicks),
                              "Pause at the authored text cue on the original clock after the eight-second opening cut.")
                if !testsPrimaryColors && !testsScopedSecondaryAppearance && !testsFraming {
                    let edit = element(testsPrimaryOffset ? "playback.primarySubtitleOffset.open" : "playback.primarySubtitleSize.open")
                    XCTAssertFalse(edit.exists, "Off must not offer appearance controls for the app’s text renderer.")
                }
                try await selectPrimaryCaptionPair(in: app, remote: remote, primaryIndex: primary,
                                                   secondaryIndex: secondary, requireSubtitle: requireSubtitle)
                if testsFraming {
                    remote.press(.menu)
                    XCTAssertTrue(sheetContent.waitForNonExistence(timeout: 8))
                    try verifyStockVideoFraming(in: app, remote: remote) { focusTransport(options) }
                } else if testsPrimaryOffset {
                    raisedVideoPosition = try await verifyPrimarySubtitleOffset(in: app, remote: remote)
                } else if testsPrimarySize {
                    try verifyPrimarySubtitleSize(in: app, remote: remote)
                } else if testsSecondaryColors {
                    try verifyStockSecondaryCaptionPalette(in: app, remote: remote)
                } else if testsSecondarySize {
                    relativeSizeSamples = try verifyStockSecondaryCaptionSize(in: app, remote: remote)
                } else if testsSecondarySpacing {
                    originalViewerSpacing = try verifyStockSecondaryCaptionSpacing(in: app, remote: remote, isPeer: false)
                }
                exactTextIndexes = [primary, secondary]
            }
            let captionActivity = try await events()
            XCTAssertFalse(captionActivity.contains { $0.event == "subtitle" && $0.subtitleIndex == bitmap })
        }
        if let exactBitmapIndex, let exactSecondaryIndex {
            XCTAssertTrue((155_000_000..<235_000_000).contains(originalTicks),
                          "Pause where only the original EDL clock, after the eight-second cut, can show the yellow cue.")
            selectExternalPGS(in: app, remote: remote, bitmap: exactBitmapIndex, secondary: exactSecondaryIndex)
            _ = try await waitForEvent(message: "Read the exact authorized selected bitmap sidecar once.") {
                $0.event == "subtitle" && $0.subtitleIndex == exactBitmapIndex && $0.authorized && $0.status == 200
            }
            _ = try await waitForEvent(message: "Read the independent selected text subtitle.") {
                $0.event == "subtitle" && $0.subtitleIndex == exactSecondaryIndex && $0.authorized && $0.status == 200
            }
            XCTAssertFalse(element("playback.primarySubtitleDelay.open").exists)
            XCTAssertFalse(element("playback.primarySubtitleSize.open").exists)
            XCTAssertFalse(element("playback.primarySubtitleOffset.open").exists)
        }
        let inSheet = try await events()
        XCTAssertEqual(inSheet.last(where: { $0.event == "progress" })?.paused, beginsPaused)
        if beginsPaused {
            XCTAssertEqual(inSheet.last(where: { $0.event == "progress" })?.ticks, originalTicks)
        }
        XCTAssertEqual(inSheet.filter { $0.event == "start" }.count, 1)
        XCTAssertFalse(inSheet.contains { $0.event == "stop" })
        if !testsFraming {
            remote.press(.menu)
            XCTAssertTrue(sheetContent.waitForNonExistence(timeout: 6), "One Back should dismiss only \(sheetTitle).")
        }
        XCTAssertTrue(close.exists, app.debugDescription)
        if testsExternalPGS {
            try await assertSubtitleBitmap(.yellow, in: app)
            XCTAssertEqual(app.staticTexts["playback.secondarySubtitleText"].label, "Independent secondary cue")
        }

        if testsPrimaryColors { try verifyStockCaptionColors(in: app) }
        if testsPrimarySize || testsPrimaryOffset {
            XCTAssertEqual(app.staticTexts["playback.subtitleText"].label, "Original primary glyphs")
            XCTAssertEqual(app.staticTexts["playback.secondarySubtitleText"].label, "Independent secondary cue")
        }
        if let raisedVideoPosition {
            let lowered = try capturePrimaryCaptionPosition("2% video", in: app)
            let height = app.frame.height
            XCTAssertEqual(lowered.primary - raisedVideoPosition.primary, 0.34 * height, accuracy: height * 0.055,
                           "The same actual video glyph must move by the chosen fraction of the screen.")
            XCTAssertEqual(lowered.primary - lowered.secondary, raisedVideoPosition.primary - raisedVideoPosition.secondary,
                           accuracy: 3, "The explicit secondary spacing must survive the primary position change.")
        }
        var ledger = try await events()
        XCTAssertEqual(ledger.last(where: { $0.event == "progress" })?.paused, beginsPaused,
                       "Dismissing the sheet by itself must preserve the underlying play state.")
        var previousPause = beginsPaused ? originalTicks : nil
        for (index, paused) in [!beginsPaused, beginsPaused, !beginsPaused, beginsPaused].enumerated() {
            remote.press(.playPause)
            let action = paused ? "pause" : "resume"
            let message = index == 0 ? "The first Play/Pause must \(action) immediately after Back from \(sheetTitle)."
                : "Play/Pause press \(index + 1) must still \(action) the same source."
            let reports = try await waitForReports(after: ledger.count) { progress($0, paused: paused) }
            let transition = reports.dropFirst(ledger.count).first { progress($0, paused: paused) }
            if expectsFirstPressLoss && index == 0 {
                XCTAssertNil(transition, "The first press now works. Run without --expect-tv-player-sheet-first-press-loss.")
                XCTAssertEqual(reports.last(where: { $0.event == "progress" })?.paused, beginsPaused)
                if !beginsPaused {
                    XCTAssertGreaterThan(reports.last(where: { $0.event == "progress" })?.ticks ?? 0, originalTicks)
                }
                break
            }
            let changed = try XCTUnwrap(transition, message)
            let ticks = try XCTUnwrap(changed.ticks)
            XCTAssertEqual(changed.method, "DirectPlay")
            XCTAssertGreaterThanOrEqual(ticks, originalTicks - 1_000_000)
            if let previousPause, !paused {
                XCTAssertEqual(Double(ticks) / 10_000_000, Double(previousPause) / 10_000_000, accuracy: 1.0)
            }
            ledger = reports
            previousPause = paused ? ticks : nil
            if testsExternalPGS && index == 0 {
                (_, ledger) = try await waitForEvent(after: ledger.count,
                                                    message: "Moving playback must cross the second authored PGS cue.") {
                    progress($0, paused: false) && ($0.ticks ?? 0) >= 250_000_000
                }
                try await assertSubtitleBitmap(.green, in: app)
            }
            if !paused && index < 3 && !(testsExternalPGS && index == 0) {
                (_, ledger) = try await waitForEvent(after: ledger.count, message: "The resumed source must advance before the next Pause.") {
                    progress($0, paused: false) && ($0.ticks ?? 0) > ticks + 3_000_000
                }
            }
        }

        if testsExternalPGS {
            try await assertSubtitleBitmap(.green, in: app)
            app.openTVExternalSubtitles(with: remote)
            let off = element("playback.captions.primary.off")
            selectCaptionPaneControl(off, in: app, remote: remote, moving: [.down, .down, .down, .up, .up])
            XCTAssertEqual(sheetContent.value as? String, "Off")
            remote.press(.menu)
            XCTAssertTrue(sheetContent.waitForNonExistence(timeout: 8))
            try await assertSubtitleBitmap(nil, in: app)
            XCTAssertEqual(app.staticTexts["playback.secondarySubtitleText"].label, "Independent secondary cue")
        }

        focusTransport(speed)
        remote.press(.select)
        let choices = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "1×")).firstMatch
        XCTAssertTrue(choices.waitForExistence(timeout: 6), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(choices.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(close.exists, "Back from the native speed menu should keep playback open.")
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        let (stop, ended) = try await waitForEvent(message: "Back should stop the original Jellyfin session once.") { $0.event == "stop" }
        XCTAssertEqual(stop.session, session)
        XCTAssertEqual(stop.source, source)
        XCTAssertEqual(stop.status, 204)
        XCTAssertEqual(ended.filter { $0.event == "negotiate" }.count, 1)
        XCTAssertEqual(ended.filter { $0.event == "edl" }.count, 1)
        XCTAssertEqual(ended.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(ended.filter { $0.event == "stop" }.count, 1)
        XCTAssertTrue(ended.contains { $0.event == "stream" && $0.authorized && [200, 206].contains($0.status) })
        if let exactBitmapIndex, let exactSecondaryIndex {
            let selectedTracks = ended.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex)
            XCTAssertEqual(selectedTracks.sorted(), [exactBitmapIndex, exactSecondaryIndex].sorted(),
                           "Only the selected edition's exact PGS and independent text may be requested.")
        }
        if let exactTextIndexes {
            XCTAssertEqual(ended.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex).sorted(), exactTextIndexes.sorted(),
                           "Editing native text appearance must keep the same selected captions without re-fetching.")
        }
        func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(ended.allSatisfy { $0.authorized && normalized($0.item) == normalized(item)
            && ($0.source == nil || $0.source.map(normalized) == normalized(source)) })
        if testsPrimaryOffset { verifySavedPrimaryOffsetInSettings(in: app, remote: remote) }
        if testsFraming { verifyStockVideoFramingDefaultInSettings(in: app, remote: remote) }
        if testsScopedSecondaryAppearance {
            let firstViewer = try XCTUnwrap(environment["MOONFIN_TV_CAPTION_PRIMARY_ID"])
            let firstName = try XCTUnwrap(environment["MOONFIN_TV_CAPTION_PRIMARY_NAME"])
            let peerID = try XCTUnwrap(environment["MOONFIN_TV_CAPTION_PEER_ID"])
            let peerName = try XCTUnwrap(environment["MOONFIN_TV_CAPTION_PEER_NAME"])
            let textIndexes = try XCTUnwrap(exactTextIndexes)
            XCTAssertTrue(ended.allSatisfy { $0.captionViewer == firstViewer })
            let initialArguments = app.launchArguments
            var checkpoint = ended.count
            var sessions = [session]
            let peer = (id: peerID, name: peerName, foreground: "white", secondary: "white")
            let original = (id: firstViewer, name: firstName, foreground: "yellow", secondary: "green")
            let viewers = testsSecondarySpacing ? [peer, original, peer] : [peer, original]
            var peerSpacing: StockCaptionSpacing?
            for (index, viewer) in viewers.enumerated() {
                app.terminate()
                app.launchArguments = initialArguments + ["-preferredStartupAccount", "jellyfin|\(address.absoluteString)|\(viewer.id)"]
                app.launch()
                playSelectedEdition()
                XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)
                let (started, _) = try await waitForEvent(after: checkpoint, message: "Stock Jellyfin should start \(viewer.name)'s exact edition.") {
                    $0.event == "start" && $0.captionViewer == viewer.id
                }
                let playback = try XCTUnwrap(started.session)
                XCTAssertFalse(sessions.contains(playback))
                sessions.append(playback)
                XCTAssertEqual(started.method, "DirectPlay")
                XCTAssertEqual(started.source, source)
                XCTAssertEqual(started.status, 204)
                XCTAssertEqual(Double(try XCTUnwrap(started.ticks)) / 10_000_000, 8, accuracy: 0.7)
                let (_, atCue) = try await waitForEvent(after: checkpoint, message: "The fresh source must reach the original authored cues.") {
                    $0.event == "progress" && $0.session == playback && $0.paused == false && ($0.ticks ?? 0) >= 160_000_000
                }
                remote.press(.playPause)
                let (paused, _) = try await waitForEvent(after: atCue.count, message: "Pause the current viewer's exact EDL source.") {
                    $0.event == "progress" && $0.session == playback && $0.paused == true
                }
                XCTAssertTrue((155_000_000..<235_000_000).contains(try XCTUnwrap(paused.ticks)))
                app.openTVExternalSubtitles(with: remote)
                try await selectPrimaryCaptionPair(in: app, remote: remote, primaryIndex: textIndexes[0],
                                                   secondaryIndex: textIndexes[1], restoresSecondary: index > 0) { index in
                    _ = try await waitForEvent(after: checkpoint, message: "Read the two exact caption tracks for \(viewer.name).") {
                        $0.event == "subtitle" && $0.subtitleIndex == index && $0.captionViewer == viewer.id && $0.source == source
                            && $0.status == 200 && $0.authorized
                    }
                }
                let isPeer = viewer.id == peerID
                if testsSecondarySpacing {
                    if index == 0 {
                        peerSpacing = try verifyStockSecondaryCaptionSpacing(in: app, remote: remote, isPeer: true)
                    } else {
                        let expected = try XCTUnwrap(isPeer ? peerSpacing : originalViewerSpacing)
                        remote.press(.menu)
                        XCTAssertTrue(sheetContent.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
                        let captured = try captureStockSecondarySpacing(isPeer ? "Peer restored Default" : "Original viewer restored +6%",
                                                                       in: app, greenSecondary: !isPeer)
                        XCTAssertEqual(captured.gap, expected.gap, accuracy: 3)
                        XCTAssertEqual(captured.primaryY, expected.primaryY, accuracy: 3)
                        XCTAssertEqual(captured.primaryPixels, expected.primaryPixels, accuracy: 65)
                        XCTAssertEqual(captured.secondaryPixels, expected.secondaryPixels, accuracy: 85)
                        app.openTVExternalSubtitles(with: remote)
                    }
                } else if testsSecondarySize {
                    let expected = try XCTUnwrap(relativeSizeSamples)
                    let captured = try captureStockDualGlyphs(isPeer ? "Peer default" : "Original viewer restored", in: app, greenSecondary: !isPeer)
                    let match = isPeer ? expected.initial : expected.final
                    XCTAssertEqual(captured.primaryPixels, match.primaryPixels, accuracy: 85)
                    XCTAssertEqual(captured.secondaryWidth, match.secondaryWidth, accuracy: 3)
                    XCTAssertEqual(captured.secondaryHeight, match.secondaryHeight, accuracy: 3)
                    XCTAssertEqual(captured.gap, match.gap, accuracy: 4)
                } else {
                    try assertStockCaptionFill(viewer.name, primary: viewer.foreground, secondary: viewer.secondary, in: app)
                }
                let settings = element("playback.captions.secondary.settings")
                selectCaptionPaneControl(settings, in: app, remote: remote, moving: Array(repeating: .down, count: 10) + Array(repeating: .up, count: 10))
                let preference = element(testsSecondarySpacing ? "playback.captions.secondary.offset"
                    : testsSecondarySize ? "playback.captions.secondary.size.open" : "playback.captions.secondary.foreground")
                let expectedValue = isPeer ? "Default" : testsSecondarySpacing ? "+6%" : testsSecondarySize ? "+50%" : "Green"
                XCTAssertTrue(preference.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(preference.label.contains(expectedValue) || preference.value as? String == expectedValue,
                              "The native settings must display the current authenticated viewer's saved value.")
                remote.press(.menu)
                XCTAssertTrue(sheetContent.waitForExistence(timeout: 8), app.debugDescription)
                remote.press(.menu)
                XCTAssertTrue(sheetContent.waitForNonExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(close.exists)
                remote.press(.menu)
                XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
                let (finished, all) = try await waitForEvent(after: checkpoint, message: "Back should stop only \(viewer.name)'s current session.") {
                    $0.event == "stop" && $0.session == playback
                }
                XCTAssertEqual(finished.status, 204)
                XCTAssertEqual(finished.ticks, paused.ticks)
                let scoped = all.dropFirst(checkpoint)
                XCTAssertTrue(scoped.allSatisfy { $0.authorized && $0.captionViewer == viewer.id && normalized($0.item) == normalized(item)
                    && ($0.source == nil || $0.source.map(normalized) == normalized(source)) })
                XCTAssertEqual(scoped.filter { ["negotiate", "edl", "start", "stop"].contains($0.event) }.map(\.event), ["negotiate", "edl", "start", "stop"])
                XCTAssertEqual(scoped.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex).sorted(), textIndexes.sorted())
                checkpoint = all.count
            }
        }
        if testsFramingRelaunch {
            let primaryViewer = try XCTUnwrap(environment["MOONFIN_BROWSE_SEARCH_USER"])
            let peerViewer = try XCTUnwrap(environment["MOONFIN_TV_PLAYBACK_INFO_PEER_NAME"])
            let peerID = try XCTUnwrap(environment["MOONFIN_TV_PLAYBACK_INFO_PEER_ID"])
            let textIndexes = try XCTUnwrap(exactTextIndexes)
            let originalArguments = app.launchArguments
            remote.press(.menu)
            XCTAssertTrue(app.buttons["Stretch"].firstMatch.waitForNonExistence(timeout: 8), app.debugDescription)
            app.terminate()
            app.launchArguments = originalArguments + ["-preferredStartupAccount", "jellyfin|\(address.absoluteString)|\(peerID)"]
            app.launch()
            XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
            openStockPlaybackSetting(in: app, remote: remote, query: "Player Zoom Mode", resultID: "player-zoom-mode", signedInAs: peerViewer)
            XCTAssertTrue(app.buttons["Fit"].firstMatch.isSelected, "The unchanged peer retains the Fit default.")
            app.terminate()
            app.launchArguments = originalArguments
            app.launch()
            XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
            openStockPlaybackSetting(in: app, remote: remote, query: "Player Zoom Mode", resultID: "player-zoom-mode", signedInAs: primaryViewer)
            XCTAssertTrue(app.buttons["Stretch"].firstMatch.isSelected, "The initial viewer restores its saved Stretch after relaunch.")
            // Start on Home with the original viewer, exactly as on a regular launch from outside Settings.
            app.terminate()
            app.launch()

            var completedSessions = [session]
            var after = ended.count
            for localCycle in [true, false] {
                playSelectedEdition(fromHome: localCycle)
                XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)
                let (fresh, _) = try await waitForEvent(after: after, message: "The reopened edition must have a distinct accepted Start.") {
                    $0.event == "start" && $0.source == source
                }
                let freshID = try XCTUnwrap(fresh.session)
                XCTAssertFalse(completedSessions.contains(freshID))
                completedSessions.append(freshID)
                XCTAssertEqual(fresh.method, "DirectPlay")
                XCTAssertEqual(fresh.status, 204)
                XCTAssertEqual(Double(try XCTUnwrap(fresh.ticks)) / 10_000_000, 8, accuracy: 0.7)
                let (_, atCue) = try await waitForEvent(after: after, message: "The fresh source must advance to the original cue.") {
                    $0.event == "progress" && $0.session == freshID && $0.paused == false && ($0.ticks ?? 0) >= 160_000_000
                }
                remote.press(.playPause)
                let (paused, _) = try await waitForEvent(after: atCue.count, message: "Pause the new native session at the same cue.") {
                    $0.event == "progress" && $0.session == freshID && $0.paused == true
                }
                XCTAssertTrue((155_000_000..<235_000_000).contains(try XCTUnwrap(paused.ticks)))
                app.openTVExternalSubtitles(with: remote)
                try await selectPrimaryCaptionPair(in: app, remote: remote, primaryIndex: textIndexes[0],
                                                   secondaryIndex: textIndexes[1], restoresSecondary: true) { index in
                    _ = try await waitForEvent(after: after, message: "The fresh session reads each exact authorized text caption.") {
                        $0.event == "subtitle" && $0.subtitleIndex == index && $0.source == source && $0.authorized && $0.status == 200
                    }
                }
                remote.press(.menu)
                XCTAssertTrue(sheetContent.waitForNonExistence(timeout: 8))
                try measureStockVideoFraming(localCycle ? "Saved Stretch after app relaunch" : "Saved Stretch after reopening the player",
                                             mode: .stretch, in: app)
                if localCycle {
                    selectStockVideoZoom(in: app, remote: remote) { focusTransport(options) }
                    try measureStockVideoFraming("Local cycle from saved Stretch to Fit", mode: .fit, in: app)
                }
                let measured = try await events()
                XCTAssertEqual(measured.last(where: { $0.event == "progress" && $0.session == freshID })?.ticks, paused.ticks)
                remote.press(.menu)
                XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
                let (finished, ledger) = try await waitForEvent(after: after, message: "Exactly this reopened session must stop.") {
                    $0.event == "stop" && $0.session == freshID
                }
                XCTAssertEqual(finished.status, 204)
                XCTAssertEqual(finished.ticks, paused.ticks)
                let freshEvents = ledger.dropFirst(after)
                XCTAssertTrue(freshEvents.allSatisfy { $0.authorized && normalized($0.item) == normalized(item)
                    && ($0.source == nil || $0.source.map(normalized) == normalized(source)) })
                for kind in ["negotiate", "edl", "start", "stop"] { XCTAssertEqual(freshEvents.filter { $0.event == kind }.count, 1, kind) }
                XCTAssertFalse(freshEvents.contains { $0.event == "hls" || $0.event == "encoderRelease" })
                XCTAssertEqual(freshEvents.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex).sorted(), textIndexes.sorted())
                after = ledger.count
            }
            let all = try await events()
            XCTAssertEqual(all.filter { $0.event == "stop" }.compactMap(\.session), completedSessions)
        }
    }

    @MainActor
    // The reference Details flow applies the explicitly selected track to the exact source that starts playback.
    func testStockJellyfinAppleTVDetailsStartsTheExactEmbeddedPGSAndAudio() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_EMBEDDED_PGS_KEY"],
              let encoded = environment["MOONFIN_TV_EMBEDDED_PGS_STOCK"],
              let mode = environment["MOONFIN_TV_EMBEDDED_PGS_DETAILS"], ["local", "fallback"].contains(mode) else {
            throw XCTSkip("Run the stock Apple TV embedded PGS fixture with --entry details.")
        }
        struct Stock: Decodable {
            let item: String
            let source: String
            let alternate: String
            let cut: String
            let library: String
            let bitmap: Int
            let bitmapName: String
            let decoyName: String
            let audio: Int
            let audioName: String
        }
        struct CaptionRoute: Decodable {
            let source: String?
            let session: String?
            let audio: String?
            let subtitle: String?
            let method: String?
        }
        struct Receipt: Decodable {
            let events: [Event]
            let captionRoutes: [CaptionRoute]
        }
        let fixture = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        let fallback = mode == "fallback"
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func wait(_ description: String, after count: Int = 0, matching predicate: (Event) -> Bool) async throws -> Event {
            let deadline = ContinuousClock.now + .seconds(30)
            repeat {
                if let event = try await receipt().events.dropFirst(count).first(where: predicate) { return event }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Event?, description)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let down = Array(repeating: XCUIRemote.Button.down, count: 8)
        let toPlay: [XCUIRemote.Button] = [.up, .up, .up, .left, .left, .left, .up, .left]
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func select(_ target: XCUIElement, _ directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(target, in: app, remote: remote, moving: directions)
        }
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        let library = element("catalog.library.\(fixture.library)")
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        select(library, [.down, .down, .right, .down, .right])
        select(element("catalog.item.\(fixture.item)"), down)

        let play = app.buttons["detail.play"].firstMatch
        let version = app.buttons["detail.version"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        let captions = app.buttons["detail.subtitles"].firstMatch
        let bitmap = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", fixture.bitmapName)).firstMatch
        let competitor = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", fixture.decoyName)).firstMatch
        select(version, down)
        select(app.buttons[fixture.cut].firstMatch, down)
        XCTAssertEqual(version.value as? String, fixture.cut)
        select(audio, [.down, .down, .right, .right, .down, .right, .down])
        select(app.buttons[fixture.audioName].firstMatch, down)
        XCTAssertTrue((audio.value as? String)?.contains("Japanese") == true, app.debugDescription)

        func openCaptions() {
            select(captions, [.down, .down, .down, .right, .down, .right])
            XCTAssertTrue(bitmap.waitForExistence(timeout: 8), app.debugDescription)
        }
        openCaptions()
        XCTAssertTrue(competitor.exists)
        remote.press(.menu)
        XCTAssertTrue(bitmap.waitForNonExistence(timeout: 8))
        XCTAssertEqual(captions.value as? String, "Automatic")
        XCTAssertTrue((audio.value as? String)?.contains("Japanese") == true)
        let cancelled = try await receipt()
        XCTAssertTrue(cancelled.events.isEmpty)
        XCTAssertTrue(cancelled.captionRoutes.isEmpty)

        openCaptions()
        select(bitmap, down)
        XCTAssertTrue(bitmap.waitForNonExistence(timeout: 8))
        XCTAssertTrue((captions.value as? String)?.contains(fixture.bitmapName) == true)
        select(play, toPlay)
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        let start = try await wait("The chosen edition should start on its original EDL source clock.") { $0.event == "start" }
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.source, fixture.source)
        XCTAssertEqual(start.method, "Transcode")
        XCTAssertEqual(start.ticks, 80_000_000)
        let started = try await receipt()
        let firstPlans = started.events.filter { $0.event == "negotiate" }
        XCTAssertEqual(firstPlans.map(\.requestedSubtitleIndex), fallback ? [-1, fixture.bitmap] : [-1],
                       "A native embedded startup must keep the planned video free of encoded subtitles.")
        XCTAssertTrue(firstPlans.allSatisfy { $0.source == fixture.source && $0.requestedAudioIndex == fixture.audio })
        let raw = started.events.filter { $0.event == "subtitle" }
        XCTAssertEqual(raw.map(\.subtitleIndex), [fixture.bitmap])
        XCTAssertTrue(raw.allSatisfy { $0.source == fixture.source && $0.authorized && $0.status == (fallback ? 404 : 200) })
        let route = try XCTUnwrap(started.captionRoutes.first { $0.session == session })
        XCTAssertEqual(route.source, fixture.source)
        XCTAssertEqual(route.audio, String(fixture.audio))
        if fallback {
            XCTAssertEqual(route.subtitle, String(fixture.bitmap))
            XCTAssertEqual(route.method?.lowercased(), "encode")
            let release = try XCTUnwrap(started.events.firstIndex { $0.event == "encoderRelease" })
            let finalPlan = try XCTUnwrap(started.events.lastIndex { $0.event == "negotiate" })
            XCTAssertLessThan(release, finalPlan, "Retire the unused plain plan before requesting the server burn.")
            XCTAssertNotEqual(started.events[release].session, session)
            try await assertSubtitleBitmap(.yellow, in: app, renderedInVideo: true)
        } else {
            XCTAssertEqual(route.subtitle, "-1")
            XCTAssertFalse(route.method?.lowercased() == "encode")
            try await assertSubtitleBitmap(.yellow, in: app)
        }

        func returnFromPlayback() {
            for _ in 0..<3 where close.exists {
                remote.press(.menu)
                if close.waitForNonExistence(timeout: 2) { break }
            }
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        }
        returnFromPlayback()
        _ = try await wait("Back should stop the exact selected playback session.") {
            $0.event == "stop" && $0.session == session && $0.status == 204
        }
        let firstClosed = try await receipt()
        XCTAssertEqual(firstClosed.events.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(firstClosed.events.filter { $0.event == "stop" }.count, 1)
        if !fallback {
            openCaptions()
            select(app.buttons["Off"].firstMatch, down + Array(repeating: .up, count: 6))
            XCTAssertEqual(captions.value as? String, "Off")
            select(play, toPlay)
            let off = try await wait("Explicit Off should preserve the source and Japanese audio.", after: firstClosed.events.count) {
                $0.event == "start"
            }
            XCTAssertEqual(off.source, fixture.source)
            XCTAssertTrue((80_000_000..<180_000_000).contains(try XCTUnwrap(off.ticks)))
            XCTAssertNotEqual(off.session, session)
            try await assertSubtitleBitmap(nil, in: app)
            let offEvents = try await receipt()
            let offRoute = try XCTUnwrap(offEvents.captionRoutes.first { $0.session == off.session })
            XCTAssertEqual(offRoute.audio, String(fixture.audio))
            XCTAssertEqual(offRoute.subtitle, "-1")
            XCTAssertFalse(offRoute.method?.lowercased() == "encode")
            XCTAssertFalse(offEvents.events.dropFirst(firstClosed.events.count).contains { $0.event == "subtitle" })
            returnFromPlayback()
            _ = try await wait("Back should also stop the exact Off playback session.") {
                $0.event == "stop" && $0.session == off.session && $0.status == 204
            }
        }
        let all = try await receipt()
        XCTAssertFalse(all.events.contains { $0.source == fixture.alternate || !$0.authorized })
    }

    @MainActor
    // The reference player selects the current edition's embedded track and exposes an explicit Off action.
    func testStockJellyfinAppleTVSelectsTheExactEmbeddedPGSOnItsActiveSource() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_EMBEDDED_PGS_KEY"],
              let encoded = environment["MOONFIN_TV_EMBEDDED_PGS_STOCK"] else {
            throw XCTSkip("Run with the signed stock Apple TV embedded PGS fixture.")
        }
        struct Stock: Decodable {
            let item: String
            let source: String
            let alternate: String
            let cut: String
            let library: String
            let bitmap: Int
            let bitmapName: String
            let decoyName: String
            let audio: Int
            let audioName: String
        }
        struct Receipt: Decodable { let events: [Event] }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        func events() async throws -> [Event] {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func wait(_ description: String, after count: Int = 0, matching predicate: (Event) -> Bool) async throws -> Event {
            let deadline = ContinuousClock.now + .seconds(25)
            repeat {
                if let event = try await events().dropFirst(count).first(where: predicate) { return event }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Event?, description)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let down = Array(repeating: XCUIRemote.Button.down, count: 8)
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func select(_ target: XCUIElement, _ directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(target, in: app, remote: remote, moving: directions)
        }
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        let library = element("catalog.library.\(stock.library)")
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        select(library, [.down, .down, .right, .down, .right])
        select(element("catalog.item.\(stock.item)"), down)
        let play = app.buttons["detail.play"].firstMatch
        let version = app.buttons["detail.version"].firstMatch
        select(version, down)
        select(app.buttons[stock.cut].firstMatch, down)
        XCTAssertEqual(version.value as? String, stock.cut)
        let audio = app.buttons["detail.audio"].firstMatch
        select(audio, [.down, .down, .right, .right, .down, .right, .down])
        select(app.buttons[stock.audioName].firstMatch, down)
        XCTAssertNotEqual(audio.value as? String, "Automatic")
        select(play, [.up, .up, .up, .left, .left, .left, .up, .left])

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12))
        let start = try await wait("The selected exact edition should start at the EDL opening cut.") {
            $0.event == "start" && $0.item == stock.item
        }
        XCTAssertTrue(start.authorized)
        XCTAssertEqual(start.source, stock.source)
        XCTAssertEqual(start.ticks, 80_000_000)
        let session = try XCTUnwrap(start.session)
        _ = try await wait("The exact original source should be playing at the opening EDL position.") {
            $0.event == "progress" && $0.session == session && $0.paused == false && ($0.ticks ?? 0) >= 80_000_000
        }
        let beforePause = try await events()
        XCTAssertTrue(beforePause.contains { $0.event == "negotiate" && $0.item == stock.item && $0.requestedAudioIndex == stock.audio })
        XCTAssertFalse(beforePause.contains { $0.event == "subtitle" || $0.source == stock.alternate })
        remote.press(.playPause)
        let paused = try await wait("Pause the exact original source before choosing a subtitle.", after: beforePause.count) {
            $0.event == "progress" && $0.session == session && $0.paused == true
        }
        XCTAssertTrue((80_000_000..<180_000_000).contains(try XCTUnwrap(paused.ticks)))
        try await assertSubtitleBitmap(nil, in: app)

        let primary = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@",
                                                       "playback.captions.primary", "Primary Subtitle")).firstMatch
        app.openTVExternalSubtitles(with: remote)
        select(primary, [.up, .up, .down, .up])
        let selection = app.cells.matching(NSPredicate(format: "label == %@", stock.bitmapName)).firstMatch
        let competitor = app.cells.matching(NSPredicate(format: "label == %@", stock.decoyName)).firstMatch
        XCTAssertTrue(competitor.waitForExistence(timeout: 8), "The picker must distinguish the independently indexed embedded bitmap tracks.\n" + app.debugDescription)
        select(selection, down)
        if !primary.waitForExistence(timeout: 2) { remote.press(.menu) }
        XCTAssertTrue(primary.waitForExistence(timeout: 8))
        _ = try await wait("The active viewer may load only the chosen embedded bitmap on the exact current edition.") {
            $0.event == "subtitle" && $0.item == stock.item && $0.source == stock.source
                && $0.authorized && $0.status == 200 && $0.subtitleIndex == stock.bitmap
        }
        XCTAssertFalse(element("playback.primarySubtitleDelay.open").exists)
        remote.press(.menu)
        XCTAssertTrue(primary.waitForNonExistence(timeout: 8))
        try await assertSubtitleBitmap(.yellow, in: app)
        let selected = try await events()
        XCTAssertEqual(selected.last { $0.event == "progress" && $0.session == session }?.ticks, paused.ticks)
        XCTAssertFalse(selected.contains { $0.event == "stop" })

        remote.press(.playPause)
        _ = try await wait("Native Play/Pause should reach the later source-clock cue after the EDL cut.", after: selected.count) {
            $0.event == "progress" && $0.session == session && $0.paused == false && ($0.ticks ?? 0) >= 260_000_000
        }
        remote.press(.playPause)
        let secondPause = try await wait("Native Play/Pause should pause the same source after the cut.", after: selected.count) {
            $0.event == "progress" && $0.session == session && $0.paused == true && ($0.ticks ?? 0) >= 260_000_000
        }
        try await assertSubtitleBitmap(.green, in: app)

        app.openTVExternalSubtitles(with: remote)
        select(element("playback.captions.primary.off"), [.down, .down, .up])
        XCTAssertTrue(primary.label.hasSuffix("Off"), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(primary.waitForNonExistence(timeout: 8))
        try await assertSubtitleBitmap(nil, in: app)
        let cleared = try await events()
        XCTAssertEqual(cleared.last { $0.event == "progress" && $0.session == session }?.ticks, secondPause.ticks)
        XCTAssertEqual(cleared.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex), [stock.bitmap])
        XCTAssertFalse(cleared.contains { $0.event == "stop" || $0.source == stock.alternate })
        for _ in 0..<3 where close.exists {
            remote.press(.menu)
            if close.waitForNonExistence(timeout: 2) { break }
        }
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        let stopped = try await wait("Only Back may stop the selected edition's one live session.") {
            $0.event == "stop" && $0.session == session && $0.status == 204
        }
        XCTAssertEqual(stopped.source, stock.source)
        XCTAssertEqual(stopped.ticks, secondPause.ticks)
        let final = try await events()
        XCTAssertEqual(final.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(final.filter { $0.event == "stop" }.count, 1)
        XCTAssertTrue(final.allSatisfy(\.authorized))
    }

    @MainActor
    // The reference Details chooser forwards the explicit subtitle on the exact selected edition.
    func testStockJellyfinDetailsStartsExactExternalPGSWithNativeAudioAndOff() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_TV_PREPLAY_PGS"] == "1", let url = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)),
              url.host == "127.0.0.1", let key = env["MOONFIN_BROWSE_SEARCH_KEY"],
              let item = env["MOONFIN_TV_PLAYBACK_INFO_ITEM"], let source = env["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let cut = env["MOONFIN_TV_PLAYBACK_INFO_CUT"], let supplied = env["MOONFIN_TV_EXTERNAL_PGS_TRACKS"] else {
            throw XCTSkip("Run with the stock Apple TV Details PGS fixture.")
        }
        struct Stock: Decodable {
            let bitmap: Int
            let bitmapName: String
            let audioName: String
        }
        struct Receipt: Decodable { let events: [Event] }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(supplied.utf8))
        func events() async throws -> [Event] {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func wait(after count: Int, matching predicate: (Event) -> Bool) async throws -> Event {
            let deadline = ContinuousClock.now + .seconds(20)
            repeat {
                if let event = try await events().dropFirst(count).first(where: predicate) { return event }
                try await Task.sleep(for: .milliseconds(160))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Event?, "Expected the next exact stock playback receipt after event \(count).")
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }

        let down = Array(repeating: XCUIRemote.Button.down, count: 7)
        let up = Array(repeating: XCUIRemote.Button.up, count: 6)
        let play = app.buttons["detail.play"].firstMatch
        let version = app.buttons["detail.version"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        let subtitles = app.buttons["detail.subtitles"].firstMatch
        let pgs = app.buttons[stock.bitmapName].firstMatch
        let japanese = app.buttons[stock.audioName].firstMatch
        let featured = app.descendants(matching: .any)["catalog.featured"].firstMatch
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        let card = featured.label.contains("Playback Diagnostics Fixture") && !featured.label.contains("Unplayed")
            ? featured : app.descendants(matching: .any)["catalog.item.\(item)"].firstMatch
        func select(_ item: XCUIElement, moving directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(item, in: app, remote: remote, moving: directions)
        }
        select(card, moving: down)
        select(version, moving: down)
        select(app.buttons[cut].firstMatch, moving: down)
        XCTAssertEqual(version.value as? String, cut)
        func openSubtitles() {
            select(subtitles, moving: [.down, .down, .right, .down, .right, .right, .down])
        }
        openSubtitles()
        XCTAssertTrue(pgs.waitForExistence(timeout: 8), "The exact MP4 edition should offer its published PGS sidecar.")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "French")).firstMatch.exists)
        remote.press(.menu)
        XCTAssertTrue(pgs.waitForNonExistence(timeout: 8))
        XCTAssertEqual(subtitles.value as? String, "Automatic")
        XCTAssertEqual(audio.value as? String, "Automatic")
        let cancelled = try await events()
        XCTAssertFalse(cancelled.contains { ["negotiate", "edl", "start", "subtitle", "stream", "hls"].contains($0.event) },
                       "Closing the native picker must leave the exact edition and choices untouched.")
        openSubtitles()
        select(pgs, moving: down)
        XCTAssertTrue(pgs.waitForNonExistence(timeout: 8))
        XCTAssertEqual(subtitles.value as? String, stock.bitmapName)

        func verifyJapaneseAudio() {
            let controls = ["Playback Options", "Playback Timeline", "Playback Speed", "AVAudibleSettings",
                            "AVLegibleSettings", "Playback Info", "Quality"].map { app.cells[$0].firstMatch }
            let audible = app.cells["AVAudibleSettings"].firstMatch
            for direction in [XCUIRemote.Button.up, .up, .down, .up] where !controls.contains(where: { $0.exists && $0.hasFocus }) {
                remote.press(direction)
            }
            XCTAssertTrue(audible.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<8 {
                if audible.hasFocus { break }
                guard let focus = controls.first(where: { $0.exists && $0.hasFocus }) else { break }
                remote.press(focus.frame.midX < audible.frame.midX ? .right : .left)
            }
            XCTAssertTrue(audible.hasFocus, app.debugDescription)
            remote.press(.select)
            let languages = app.cells.matching(identifier: "AVLanguagesMenu")
            let japaneseRows = app.cells.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese"))
            if !japaneseRows.firstMatch.waitForExistence(timeout: 2), languages.firstMatch.exists {
                for _ in 0..<5 where !languages.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(.down) }
                XCTAssertTrue(languages.allElementsBoundByIndex.contains(where: \.hasFocus))
                remote.press(.select)
            }
            XCTAssertTrue(japaneseRows.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(japaneseRows.allElementsBoundByIndex.contains { $0.isSelected || $0.label.hasPrefix("selected") },
                          "The native audio track must still be the explicitly selected Japanese stream.")
            remote.press(.menu)
            if languages.firstMatch.exists { remote.press(.menu) }
        }

        func playEdition(bitmap: Bool, japaneseAudio: Bool) async throws {
            let before = try await events()
            select(play, moving: up + [.left, .left, .up, .left, .down])
            let negotiation = try await wait(after: before.count) { $0.event == "negotiate" }
            XCTAssertEqual(negotiation.source, source)
            XCTAssertEqual(negotiation.allowsDirectPlay, true,
                           "A selected local PGS sidecar or Off should not force Jellyfin to encode the selected MP4.")
            XCTAssertNil(negotiation.requestedSubtitleIndex)
            XCTAssertNil(negotiation.requestedAudioIndex)
            let start = try await wait(after: before.count) { $0.event == "start" }
            let session = try XCTUnwrap(start.session)
            XCTAssertEqual(start.source, source)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, 8, accuracy: 0.8)
            _ = try await wait(after: before.count) {
                $0.event == "progress" && $0.session == session && ($0.ticks ?? 0) >= 155_000_000
            }
            let moving = try await events()
            remote.press(.playPause)
            let paused = try await wait(after: moving.count) { $0.event == "progress" && $0.session == session && $0.paused == true }
            if bitmap {
                XCTAssertTrue((155_000_000..<235_000_000).contains(paused.ticks ?? 0))
                try await assertSubtitleBitmap(.yellow, in: app)
            } else {
                try await assertSubtitleBitmap(nil, in: app)
            }
            if japaneseAudio { verifyJapaneseAudio() }
            let close = app.playerCloseControl
            for _ in 0..<3 where close.exists {
                remote.press(.menu)
                if close.waitForNonExistence(timeout: 2) { break }
            }
            XCTAssertTrue(close.waitForNonExistence(timeout: 8))
            let stop = try await wait(after: before.count) { $0.event == "stop" && $0.session == session }
            XCTAssertEqual(stop.source, source)
            XCTAssertEqual(stop.status, 204)
            let all = try await events()
            let played = Array(all.dropFirst(before.count))
            XCTAssertEqual(played.filter { $0.event == "negotiate" }.count, 1)
            XCTAssertEqual(played.filter { $0.event == "start" }.count, 1)
            XCTAssertEqual(played.filter { $0.event == "stop" }.count, 1)
            XCTAssertEqual(played.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex), bitmap ? [stock.bitmap] : [])
            XCTAssertFalse(played.contains { $0.event == "hls" || $0.event == "encoderRelease" })
            func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
            XCTAssertTrue(played.allSatisfy { $0.authorized && normalized($0.item) == normalized(item)
                && ($0.source == nil || $0.source.map(normalized) == normalized(source)) })
        }
        try await playEdition(bitmap: true, japaneseAudio: false)

        select(audio, moving: down + [.right, .down, .right] + up)
        select(japanese, moving: down)
        XCTAssertEqual(audio.value as? String, stock.audioName)
        XCTAssertEqual(subtitles.value as? String, stock.bitmapName)
        try await playEdition(bitmap: true, japaneseAudio: true)

        openSubtitles()
        select(app.buttons["Off"].firstMatch, moving: down)
        XCTAssertEqual(subtitles.value as? String, "Off")
        XCTAssertEqual(audio.value as? String, stock.audioName)
        try await playEdition(bitmap: false, japaneseAudio: true)
    }

    @MainActor
    // Translates the reference's warm explicit subtitle carry without losing its forced/full distinction.
    func testStockJellyfinEpisodesCarryTheExactExternalPGSAfterAcceptedStop() async throws {
        try await verifyStockJellyfinEpisodePGSHandoff(.episodes)
    }

    @MainActor
    func testStockJellyfinEpisodesCarryTheExactEmbeddedPGSAfterAcceptedStop() async throws {
        try await verifyStockJellyfinEpisodePGSHandoff(.embeddedEpisodes)
    }

    @MainActor
    func testStockJellyfinTerminalNextUpCarriesTheExactEmbeddedPGS() async throws {
        try await verifyStockJellyfinEpisodePGSHandoff(.embeddedNextUp)
    }

    @MainActor
    func testStockJellyfinTerminalAutoplayCarriesTheExactEmbeddedPGS() async throws {
        try await verifyStockJellyfinEpisodePGSHandoff(.embeddedAutoplay)
    }

    @MainActor
    func testStockJellyfinCreditsNextUpCarriesTheExactEmbeddedPGS() async throws {
        try await verifyStockJellyfinEpisodePGSHandoff(.embeddedEarlyNextUp)
    }

    @MainActor
    func testStockJellyfinCreditsAutoplayCarriesTheExactEmbeddedPGS() async throws {
        try await verifyStockJellyfinEpisodePGSHandoff(.embeddedEarlyAutoplay)
    }

    @MainActor
    func testStockJellyfinCreditsNextUpBackKeepsTheOriginalEmbeddedPGS() async throws {
        try await verifyStockJellyfinEpisodePGSHandoff(.embeddedEarlyBack)
    }

    @MainActor
    func testStockJellyfinCreditsOffersSkipWithEmbeddedPGSByDefault() async throws {
        try await verifyStockJellyfinEpisodePGSHandoff(.embeddedEarlyDefault)
    }

    @MainActor
    func testStockJellyfinNextUpCarriesTheExactExternalPGSAfterAcceptedStop() async throws {
        try await verifyStockJellyfinEpisodePGSHandoff(.nextUp)
    }

    @MainActor
    func testStockJellyfinTimedNextUpCarriesTheExactExternalPGSAfterAcceptedStop() async throws {
        try await verifyStockJellyfinEpisodePGSHandoff(.autoplay)
    }

    private enum StockPGSEpisodeRoute {
        case episodes, embeddedEpisodes, nextUp, autoplay, embeddedNextUp, embeddedAutoplay
        case embeddedEarlyNextUp, embeddedEarlyAutoplay, embeddedEarlyBack, embeddedEarlyDefault

        var usesEpisodePicker: Bool { self == .episodes || self == .embeddedEpisodes }
        var usesEarlyCredits: Bool { [.embeddedEarlyNextUp, .embeddedEarlyAutoplay, .embeddedEarlyBack, .embeddedEarlyDefault].contains(self) }
        var carriesEmbedded: Bool { usesEarlyCredits || [.embeddedEpisodes, .embeddedNextUp, .embeddedAutoplay].contains(self) }
        var usesAutoplay: Bool { [.autoplay, .embeddedAutoplay, .embeddedEarlyAutoplay].contains(self) }
    }

    @MainActor
    private func verifyStockJellyfinEpisodePGSHandoff(_ route: StockPGSEpisodeRoute) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = environment["MOONFIN_TV_PGS_EPISODES_KEY"],
              let encoded = environment["MOONFIN_TV_PGS_EPISODES_STOCK"],
              let mode = environment["MOONFIN_TV_PGS_EPISODES_MODE"],
              ["accepted", "refused", "release-refused", "off", "ambiguous", "unavailable"].contains(mode) else {
            throw XCTSkip("Run with the stock TV PGS episode fixture.")
        }
        struct Episode: Decodable {
            let id: String
            let source: String
            let start: Double
            let runtime: Int64
            let bitmap: Int
            let bitmapTitle: String
            let audio: Int
            let audioName: String
        }
        struct Stock: Decodable {
            let library: String
            let series: String
            let season: String
            let otherSource: String
            let first: Episode
            let second: Episode
            let creditsStart: Int64?
            let creditsEnd: Int64?
        }
        struct CaptionRoute: Decodable {
            let source: String?
            let session: String?
            let audio: String?
            let subtitle: String?
            let method: String?
        }
        struct Receipt: Decodable {
            let events: [Event]
            let captionRoutes: [CaptionRoute]
        }
        let embedded = route.carriesEmbedded
        let embeddedNextUp = embedded && !route.usesEpisodePicker
        let stock = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        XCTAssertNotEqual(stock.first.bitmap, stock.second.bitmap)
        XCTAssertNotEqual(stock.first.audio, stock.second.audio)
        func receipt(_ route: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func events(_ route: String = "state", method: String = "GET") async throws -> [Event] {
            try await receipt(route, method: method).events
        }
        func assertEmbeddedRendition(_ playback: Event, audio: Int, in receipt: Receipt) throws {
            let hls = try XCTUnwrap(receipt.captionRoutes.first { $0.session == playback.session })
            XCTAssertEqual(hls.source, playback.source)
            XCTAssertEqual(hls.audio, String(audio))
            XCTAssertTrue(hls.subtitle == nil || hls.subtitle == "-1")
            XCTAssertNotEqual(hls.method?.lowercased(), "encode")
        }
        func wait(_ description: String, timeout: Duration = .seconds(18), for predicate: (Event) -> Bool) async throws -> Event {
            let deadline = ContinuousClock.now + timeout
            repeat {
                if let matching = try await events().first(where: predicate) { return matching }
                try await Task.sleep(for: .milliseconds(140))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Event?, description)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let autoplay = route.usesAutoplay
        let timeoutSeconds = route == .embeddedEarlyAutoplay ? 15 : autoplay ? 9 : 0
        app.launchArguments = ["-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-autoplayNextEpisode", autoplay ? "YES" : "NO", "-playback.nextUpDisplay", "extended",
                               "-playback.nextUpTimeout", String(timeoutSeconds * 1_000),
                               "-playback.mediaSegmentCountdown", "both", "-siloMediaSegmentActions", "intro:askToSkip,outro:askToSkip"]
        if route != .embeddedEarlyDefault {
            app.launchArguments += ["-replace_skip_outro_with_next_up", route.usesEarlyCredits ? "YES" : "NO"]
        }
        app.launch()
        defer { app.terminate() }
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func select(_ target: XCUIElement, _ directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(target, in: app, remote: remote, moving: directions)
        }
        let down = Array(repeating: XCUIRemote.Button.down, count: 8)
        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus && !libraries.hasFocus { remote.press(.up) }
        if !libraries.hasFocus { remote.press(.right) }
        let library = element("catalog.library.\(stock.library)")
        if !library.waitForExistence(timeout: 2) { remote.press(.select) }
        select(library, [.down, .down, .right, .down, .right])
        select(element("catalog.item.\(stock.series)"), down)
        select(element("catalog.item.\(stock.season)"), down)
        select(element("catalog.item.\(stock.first.id)"), down)
        if embedded {
            let audio = app.buttons["detail.audio"].firstMatch
            select(audio, [.down, .down, .down, .right, .down, .right])
            select(app.buttons[stock.first.audioName].firstMatch, down)
            XCTAssertTrue((audio.value as? String)?.contains("Japanese") == true)
            select(app.buttons["detail.play"].firstMatch, [.up, .up, .left, .left, .up, .left])
        } else {
            select(app.buttons["detail.play"].firstMatch, [.up, .left, .up])
        }
        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 12))
        let first = try await wait("The exact first episode should start on its original source clock.") {
            $0.event == "start" && $0.item == stock.first.id
        }
        XCTAssertEqual(first.source, stock.first.source)
        XCTAssertEqual(first.method, embedded ? "Transcode" : "DirectPlay")
        XCTAssertEqual(first.ticks, Int64(stock.first.start * 10_000_000))
        _ = try await wait("The first episode must advance on its original clock.") {
            $0.event == "progress" && $0.session == first.session && $0.paused == false
                && ($0.ticks ?? 0) >= Int64(stock.first.start * 10_000_000) + (embedded ? 0 : 1)
        }
        remote.press(.playPause)
        let paused = try await wait("Pause the exact original episode.") {
            $0.event == "progress" && $0.session == first.session && $0.paused == true
        }

        let controls = ["Playback Options", "Playback Timeline", "Playback Speed", "AVAudibleSettings",
                        "AVLegibleSettings", "Playback Info", "Quality", "Episodes"].map { app.cells[$0].firstMatch }
        func selectTransport(_ identifier: String) {
            let target = app.cells[identifier].firstMatch
            for direction in [XCUIRemote.Button.up, .up, .down, .up] where !controls.contains(where: { $0.exists && $0.hasFocus }) {
                remote.press(direction)
            }
            XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<8 {
                if target.hasFocus { break }
                guard let focused = controls.first(where: { $0.exists && $0.hasFocus }) else { break }
                remote.press(focused.frame.midX < target.frame.midX ? .right : .left)
            }
            XCTAssertTrue(target.hasFocus, app.debugDescription)
            remote.press(.select)
        }
        func showAudio() {
            selectTransport("AVAudibleSettings")
            let languages = app.cells.matching(identifier: "AVLanguagesMenu")
            if !audioRows("Japanese").firstMatch.waitForExistence(timeout: 2), languages.firstMatch.exists {
                for _ in 0..<5 where !languages.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(.down) }
                XCTAssertTrue(languages.allElementsBoundByIndex.contains(where: \.hasFocus))
                remote.press(.select)
            }
            XCTAssertTrue(audioRows("Japanese").firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        }
        func audioRows(_ name: String) -> XCUIElementQuery {
            app.cells.matching(NSPredicate(format: "label CONTAINS[c] %@", name))
        }
        func audioSelected(_ name: String) -> Bool {
            audioRows(name).allElementsBoundByIndex.contains { $0.isSelected || $0.label.hasPrefix("selected") }
        }
        func leaveAudio() {
            for _ in 0..<2 where audioRows("Japanese").firstMatch.exists { remote.press(.menu) }
        }

        if embedded {
            try await assertEmbeddedRendition(first, audio: stock.first.audio, in: receipt())
        } else {
            showAudio()
            XCTAssertTrue(audioSelected("English"), app.debugDescription)
            let japanese = audioRows("Japanese")
            for direction in down where !japanese.allElementsBoundByIndex.contains(where: \.hasFocus) { remote.press(direction) }
            XCTAssertTrue(japanese.allElementsBoundByIndex.contains(where: \.hasFocus))
            remote.press(.select)
            if !japanese.firstMatch.waitForExistence(timeout: 2) { showAudio() }
            XCTAssertTrue(audioSelected("Japanese"), app.debugDescription)
            leaveAudio()
        }

        app.openTVExternalSubtitles(with: remote)
        let primary = embedded ? app.buttons.matching(NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@",
                                                                  "playback.captions.primary", "Primary Subtitle")).firstMatch
            : element("playback.captions.primary")
        select(primary, [.up, .up, .down, .up])
        let bitmap = embedded ? app.cells.matching(NSPredicate(format: "label == %@", stock.first.bitmapTitle)).firstMatch
            : element("playback.captions.primary.external.\(stock.first.bitmap)")
        select(bitmap, down)
        if !primary.waitForExistence(timeout: 2) { remote.press(.menu) }
        XCTAssertTrue(primary.waitForExistence(timeout: 8))
        _ = try await wait("The current viewer should fetch only the selected first-episode bitmap.") {
            $0.event == "subtitle" && $0.item == stock.first.id && $0.source == stock.first.source
                && $0.subtitleIndex == stock.first.bitmap && $0.authorized && $0.status == 200
        }
        if mode == "off" {
            select(element("playback.captions.primary.off"), down)
            if embedded { XCTAssertTrue(primary.label.hasSuffix("Off"), app.debugDescription) }
            else { XCTAssertEqual(primary.value as? String, "Off") }
        }
        remote.press(.menu)
        XCTAssertTrue(primary.waitForNonExistence(timeout: 8))
        try await assertSubtitleBitmap(mode == "off" ? nil : .yellow, in: app)

        let next = app.buttons["playback.next-up.play"].firstMatch
        if route.usesEarlyCredits {
            let creditsStart = try XCTUnwrap(stock.creditsStart)
            let creditsEnd = try XCTUnwrap(stock.creditsEnd)
            _ = try await wait("The current viewer must read the exact original’s stock Outro.") {
                $0.event == "segments" && $0.item == stock.first.id && $0.authorized && $0.status == 200
            }
            remote.press(.playPause)
            let skip = app.buttons["Skip Credits"].firstMatch
            if route == .embeddedEarlyDefault {
                XCTAssertTrue(skip.waitForExistence(timeout: 24), app.debugDescription)
                XCTAssertFalse(next.exists, "The unset preference should keep Skip Credits.")
            } else {
                XCTAssertTrue(next.waitForExistence(timeout: 24), app.debugDescription)
                XCTAssertFalse(skip.exists)
            }
            let beforePause = try await events()
            remote.press(.playPause)
            let atCredits = try await wait("Pause the original source inside the actual Credits before choosing a successor.") {
                $0.event == "progress" && $0.session == first.session && $0.source == stock.first.source && $0.paused == true
                    && (creditsStart..<creditsEnd).contains($0.ticks ?? -1)
            }
            XCTAssertFalse(beforePause.contains { $0.event.hasPrefix("stop") || $0.event == "watched" || $0.item == stock.second.id })
            if route == .embeddedEarlyBack || route == .embeddedEarlyDefault {
                if route == .embeddedEarlyBack {
                    remote.press(.menu)
                    XCTAssertTrue(next.waitForNonExistence(timeout: 6), app.debugDescription)
                    XCTAssertTrue(close.exists)
                    try await assertSubtitleBitmap(.yellow, in: app)
                    let afterBack = try await events()
                    XCTAssertFalse(afterBack.contains { $0.event.hasPrefix("stop") || $0.event == "watched" || $0.item == stock.second.id })
                    XCTAssertEqual(afterBack.last(where: { $0.event == "progress" })?.ticks, atCredits.ticks)
                    remote.press(.playPause)
                    let resumed = try await wait("The first Play/Pause after Back must resume the original at its Credits position.") {
                        $0.event == "progress" && $0.session == first.session && $0.source == stock.first.source && $0.paused == false
                            && (creditsStart..<creditsEnd).contains($0.ticks ?? -1)
                    }
                    XCTAssertEqual(Double(try XCTUnwrap(resumed.ticks)), Double(try XCTUnwrap(atCredits.ticks)), accuracy: 4_000_000)
                    XCTAssertFalse(next.exists)
                } else {
                    try await assertSubtitleBitmap(.yellow, in: app)
                }
                for _ in 0..<3 where close.exists {
                    remote.press(.menu)
                    if close.waitForNonExistence(timeout: 2) { break }
                }
                XCTAssertTrue(close.waitForNonExistence(timeout: 8))
                let stopped = try await wait("Explicit close stops only the original viewer session.") {
                    $0.event == "stop" && $0.session == first.session && $0.source == stock.first.source && $0.status == 204
                }
                XCTAssertLessThan(try XCTUnwrap(stopped.ticks), creditsEnd)
                let closed = try await events()
                XCTAssertEqual(closed.filter { $0.event == "start" }.map(\.session), [first.session])
                XCTAssertEqual(closed.filter { $0.event == "stop" }.map(\.session), [first.session])
                XCTAssertEqual(closed.filter { $0.event == "subtitle" }.compactMap(\.subtitleIndex), [stock.first.bitmap])
                XCTAssertFalse(closed.contains { $0.event == "watched" || $0.item == stock.second.id || $0.source == stock.otherSource })
                return
            }
        }

        var countdownEnds: ContinuousClock.Instant?
        if route.usesEpisodePicker {
            selectTransport("Episodes")
            let current = element("playback.episodes.item.\(stock.first.id)")
            XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(current.hasFocus || app.cells.containing(.button, identifier: current.identifier)
                .allElementsBoundByIndex.contains(where: \.hasFocus), app.debugDescription)
            select(element("playback.episodes.item.\(stock.second.id)"), down)
        } else {
            if !route.usesEarlyCredits { remote.press(.playPause) }
            if embeddedNextUp && !route.usesEarlyCredits {
                let naturalEnd = try await wait("Let the original episode finish before selecting Play Next.", timeout: .seconds(35)) {
                    $0.event == "stopPending" && $0.session == first.session
                }
                XCTAssertEqual(naturalEnd.ticks, stock.first.runtime)
                let beforeActivation = try await events()
                XCTAssertFalse(beforeActivation.contains { $0.event == "stop" || $0.item == stock.second.id })
            }
            XCTAssertTrue(next.waitForExistence(timeout: 32), app.debugDescription)
            XCTAssertTrue(next.label.contains("Second Signal"), next.label)
            if autoplay {
                let timer = app.staticTexts["playback.next-up.countdown"].firstMatch
                XCTAssertTrue(timer.waitForExistence(timeout: 3), app.debugDescription)
                let remaining = try XCTUnwrap(timer.label.split(separator: ":").last.flatMap { Int($0) })
                XCTAssertTrue((embeddedNextUp ? 1...timeoutSeconds : 4...9).contains(remaining), timer.label)
                countdownEnds = .now + .seconds(remaining)
            } else {
                XCTAssertTrue(next.hasFocus, app.debugDescription)
                remote.press(.select)
            }
        }
        let retiring = try await wait("The exact first source/session must ask Jellyfin to Stop before switching.") {
            $0.event == "stopPending" && $0.item == stock.first.id && $0.source == stock.first.source && $0.session == first.session
        }
        XCTAssertTrue(retiring.authorized)
        if !route.usesEpisodePicker {
            XCTAssertEqual(retiring.ticks, stock.first.runtime, "Next Up retires the exact completed original on its source clock.")
        }
        if let countdownEnds {
            try await Task.sleep(until: countdownEnds + .milliseconds(500), clock: .continuous)
        }
        try await Task.sleep(for: .milliseconds(400))
        let held = try await events()
        XCTAssertFalse(held.contains { $0.item == stock.second.id },
                       "No successor negotiation, EDL, media, or caption may happen before the old Stop is accepted.")
        if route.usesEarlyCredits { XCTAssertFalse(held.contains { $0.event == "watched" }) }
        if route.usesEpisodePicker {
            XCTAssertEqual(held.last(where: { $0.session == first.session && $0.event == "progress" })?.ticks, paused.ticks)
        } else {
            XCTAssertFalse(held.contains { $0.event == "stop" }, "Only the viewer's exact original Stop may be pending.")
            _ = try await events("release", method: "POST")
        }
        if embeddedNextUp {
            _ = try await wait("Jellyfin must receive the exact original encoder release after Stop.") {
                $0.event == "encoderPending" && $0.session == first.session && $0.authorized
            }
            let encoderHeld = try await events()
            XCTAssertTrue(encoderHeld.contains {
                $0.event == "stop" && $0.session == first.session && $0.status == (mode == "refused" ? 409 : 204)
            })
            XCTAssertFalse(encoderHeld.contains {
                $0.item == stock.second.id || ($0.event == "encoderRelease" && $0.session == first.session)
            }, "The successor must still make no requests before encoder release is accepted.")
            _ = try await events("release-encoder", method: "POST")
        }

        if ["refused", "release-refused"].contains(mode) {
            let refused = try await wait("The exact original playback cleanup refusal must be surfaced.") {
                $0.event == (mode == "refused" ? "stop" : "encoderRelease") && $0.session == first.session && $0.status == 409
            }
            if mode == "refused" { XCTAssertEqual(refused.source, stock.first.source) }
            let alert = app.alerts["Playback Unavailable"].firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(alert.buttons[route.usesEpisodePicker ? "OK" : "Close Player"].exists, app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
            if route.usesEpisodePicker {
                XCTAssertTrue(close.exists)
                try await assertSubtitleBitmap(.yellow, in: app)
            } else {
                XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(app.buttons["detail.play"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            }
        } else {
            if route.usesEpisodePicker { _ = try await events("release", method: "POST") }
            _ = try await wait("The first Stop must be accepted.") {
                $0.event == "stop" && $0.session == first.session && $0.status == 204
            }
            let successor = try await wait("The exact authorized successor should start after Stop.") {
                $0.event == "start" && $0.item == stock.second.id
            }
            XCTAssertNotEqual(successor.session, first.session)
            XCTAssertEqual(successor.source, stock.second.source)
            XCTAssertEqual(successor.method, embedded ? "Transcode" : "DirectPlay")
            XCTAssertEqual(successor.ticks, Int64(stock.second.start * 10_000_000))
            if mode == "accepted" || mode == "unavailable" {
                _ = try await wait("Carry the active bitmap to its uniquely matching reindexed sidecar on the chosen successor edition.") {
                    $0.event == "subtitle" && $0.item == stock.second.id && $0.source == stock.second.source
                        && $0.subtitleIndex == stock.second.bitmap && $0.authorized && $0.status == (mode == "unavailable" ? 404 : 200)
                }
            }
            try await assertSubtitleBitmap(mode == "accepted" ? .green : nil, in: app)
            if embedded {
                try await assertEmbeddedRendition(successor, audio: stock.second.audio, in: receipt())
            } else {
                showAudio()
                XCTAssertTrue(audioSelected("Japanese"), "The independently chosen Japanese audio must survive the episode handoff.")
                leaveAudio()
            }
            let carried = try await events()
            let stopped = try XCTUnwrap(carried.firstIndex { $0.event == "stop" && $0.session == first.session && $0.status == 204 })
            let firstSuccessorActivity = try XCTUnwrap(carried.firstIndex { $0.item == stock.second.id })
            XCTAssertLessThan(stopped, firstSuccessorActivity)
            let newCaptions = carried.filter { $0.event == "subtitle" && $0.item == stock.second.id }
            XCTAssertEqual(newCaptions.compactMap(\.subtitleIndex), ["accepted", "unavailable"].contains(mode) ? [stock.second.bitmap] : [])
            XCTAssertTrue(newCaptions.allSatisfy { $0.source == stock.second.source && $0.authorized })
            XCTAssertFalse(carried.contains { $0.source == stock.otherSource || (!embedded && $0.event == "hls") })
            if embedded {
                XCTAssertEqual(carried.filter { $0.item == stock.second.id && $0.event == "negotiate" }.count, 1)
                let released = try XCTUnwrap(carried.firstIndex {
                    $0.event == "encoderRelease" && $0.session == first.session && $0.status == 204
                })
                XCTAssertLessThan(stopped, released)
                XCTAssertLessThan(released, firstSuccessorActivity)
            }
        }
        for _ in 0..<3 where close.exists {
            remote.press(.menu)
            if close.waitForNonExistence(timeout: 2) { break }
        }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        if mode == "refused" && route.usesEpisodePicker {
            _ = try await wait("Back should retire the still-active original session after the refused episode switch.") {
                $0.event == "stop" && $0.session == first.session && $0.status == 204
            }
        }
        let final = try await events()
        XCTAssertEqual(final.filter { $0.event == "start" }.count, ["refused", "release-refused"].contains(mode) ? 1 : 2)
        XCTAssertTrue(final.allSatisfy(\.authorized))
        if mode == "refused" {
            XCTAssertFalse(final.contains { $0.item == stock.second.id || $0.source == stock.otherSource })
            let statuses = final.filter { $0.event == "stop" && $0.session == first.session }.map(\.status)
            XCTAssertEqual(statuses, route.usesEpisodePicker ? [409, 204] : [409])
            if embeddedNextUp {
                XCTAssertEqual(final.filter { $0.event == "encoderRelease" && $0.session == first.session }.map(\.status), [204])
            }
        } else if mode == "release-refused" {
            XCTAssertFalse(final.contains { $0.item == stock.second.id || $0.source == stock.otherSource })
            XCTAssertEqual(final.filter { $0.event == "stop" && $0.session == first.session }.map(\.status), [204])
            XCTAssertEqual(final.filter { $0.event == "encoderRelease" && $0.session == first.session }.map(\.status), [409])
        } else if embeddedNextUp {
            XCTAssertEqual(final.filter { $0.event == "stop" && $0.session == first.session }.map(\.status), [204])
            XCTAssertEqual(final.filter { $0.event == "encoderRelease" && $0.session == first.session }.map(\.status), [204])
        }
    }

    @MainActor
    private func selectCaptionPaneControl(_ target: XCUIElement, in app: XCUIApplication, remote: XCUIRemote,
                                          moving directions: [XCUIRemote.Button]) {
        XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
        func focused() -> Bool {
            if target.hasFocus { return true }
            let rows = app.cells.matching(NSPredicate(format: "label == %@", target.label))
            return rows.allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(.button, identifier: target.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        for direction in directions {
            if focused() { break }
            remote.press(direction)
        }
        XCTAssertTrue(focused(), app.debugDescription)
        remote.press(.select)
    }

    @MainActor
    // Translates external_pgs_subtitles_test.dart and verifies exact decoded glyphs rather than the row alone.
    private func selectExternalPGS(in app: XCUIApplication, remote: XCUIRemote, bitmap: Int, secondary: Int) {
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        let directions = Array(repeating: XCUIRemote.Button.down, count: 5) + Array(repeating: .up, count: 5)
        let primary = element("playback.captions.primary")
        selectCaptionPaneControl(element("playback.captions.secondary"), in: app, remote: remote, moving: directions)
        selectCaptionPaneControl(element("playback.captions.secondary.\(secondary)"), in: app, remote: remote, moving: directions)
        if !primary.waitForExistence(timeout: 2) { remote.press(.menu) }
        XCTAssertTrue(primary.waitForExistence(timeout: 8))
        selectCaptionPaneControl(primary, in: app, remote: remote, moving: [.up, .up, .up, .down, .down])
        let selected = element("playback.captions.primary.external.\(bitmap)")
        XCTAssertTrue(selected.waitForExistence(timeout: 8),
                      "The exact advertised stock Jellyfin external PGS should be selectable on the unchanged Direct Play source.")
        selectCaptionPaneControl(selected, in: app, remote: remote, moving: directions)
        if !primary.waitForExistence(timeout: 2) { remote.press(.menu) }
        XCTAssertTrue(primary.waitForExistence(timeout: 8))
    }

    private enum BitmapCueColor { case yellow, green }

    @MainActor
    private func assertSubtitleBitmap(_ expected: BitmapCueColor?, in app: XCUIApplication,
                                      renderedInVideo: Bool = false, stage: String? = nil) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        let bitmap = app.images["playback.subtitleBitmap"].firstMatch
        while ContinuousClock.now < deadline {
            let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            let width = 160
            let height = 90
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            XCTAssertTrue(drawn)
            var yellow = 0
            var green = 0
            var magenta = 0
            for y in 20..<70 {
                for x in 35..<125 {
                    let index = (y * width + x) * 4
                    let r = pixels[index]
                    let g = pixels[index + 1]
                    let b = pixels[index + 2]
                    if r > 185 && g > 145 && b < 95 { yellow += 1 }
                    if g > 165 && r < 105 && b < 115 { green += 1 }
                    if r > 160 && b > 160 && g < 100 { magenta += 1 }
                }
            }
            let matchesRenderingPath = renderedInVideo ? !bitmap.exists : bitmap.exists
            switch expected {
            case .yellow where matchesRenderingPath && yellow > 25 && green < 8 && magenta < 8:
                if let stage { print("Exact stock embedded PGS at \(stage) showed \(yellow) yellow pixels.") }
                return
            case .green where matchesRenderingPath && green > 25 && yellow < 8 && magenta < 8:
                if let stage { print("Exact stock embedded PGS at \(stage) showed \(green) green pixels.") }
                return
            case nil where !bitmap.exists && yellow < 8 && green < 8 && magenta < 8: return
            default: try await Task.sleep(for: .milliseconds(300))
            }
        }
        let receipt = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        receipt.name = "Stock Apple TV PGS color mismatch"
        receipt.lifetime = .keepAlways
        add(receipt)
        XCTFail("The selected exact PGS bitmap should render its authored source-clock color, then disappear when turned Off.")
    }

    @MainActor
    private func measureCaptionGlyphs(_ cue: XCUIElement, screenshot: XCUIScreenshot, in app: XCUIApplication,
                                      green: Bool = false) throws
        -> (pixels: Int, centerY: Double) {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let frame = cue.frame.offsetBy(dx: -app.frame.minX, dy: -app.frame.minY)
        let scaleX = CGFloat(image.width) / app.frame.width
        let scaleY = CGFloat(image.height) / app.frame.height
        let region = CGRect(x: frame.minX * scaleX, y: frame.minY * scaleY,
                            width: frame.width * scaleX, height: frame.height * scaleY).integral
        let cropped = try XCTUnwrap(image.cropping(to: region), "The exact cue must be on screen.")
        let width = cropped.width
        let height = cropped.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        var ink = 0
        var rowSum = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = pixels[index], g = pixels[index + 1], b = pixels[index + 2]
            let matches = green ? r < 100 && g > 160 && b < 105 : r > 200 && g > 200 && b > 200
            guard matches else { continue }
            ink += 1
            rowSum += index / (width * 4)
        }
        XCTAssertGreaterThan(ink, 35, "Visible caption glyphs with the expected fill are required.")
        return (ink, Double(region.minY) / Double(scaleY) + Double(rowSum) / Double(max(ink, 1)) / Double(scaleY))
    }

    @MainActor
    private func selectPrimaryCaptionPair(in app: XCUIApplication, remote: XCUIRemote, primaryIndex: Int,
                                          secondaryIndex: Int, restoresSecondary: Bool = false,
                                          requireSubtitle: (Int) async throws -> Void) async throws {
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        let down = Array(repeating: XCUIRemote.Button.down, count: 7)
        let up = Array(repeating: XCUIRemote.Button.up, count: 7)
        func select(_ item: XCUIElement, _ directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(item, in: app, remote: remote, moving: directions)
        }
        let primary = element("playback.captions.primary")
        let secondary = element("playback.captions.secondary")
        if !restoresSecondary {
            select(secondary, down + up)
            select(element("playback.captions.secondary.\(secondaryIndex)"), down + up)
            if !primary.waitForExistence(timeout: 2) { remote.press(.menu) }
            XCTAssertTrue(primary.waitForExistence(timeout: 8))
        }
        try await requireSubtitle(secondaryIndex)
        select(primary, up + down)
        select(element("playback.captions.primary.external.\(primaryIndex)"), down + up)
        if !primary.waitForExistence(timeout: 2) { remote.press(.menu) }
        XCTAssertTrue(primary.waitForExistence(timeout: 8))
        try await requireSubtitle(primaryIndex)
    }

    @MainActor
    private func capturePrimaryCaptionPosition(_ name: String, in app: XCUIApplication) throws
        -> (primary: Double, secondary: Double) {
        let primary = app.staticTexts["playback.subtitleText"].firstMatch
        let secondary = app.staticTexts["playback.secondarySubtitleText"].firstMatch
        XCTAssertEqual(primary.label, "Original primary glyphs")
        XCTAssertEqual(secondary.label, "Independent secondary cue")
        let screenshot = XCUIScreen.main.screenshot()
        let first = try measureCaptionGlyphs(primary, screenshot: screenshot, in: app).centerY
        let second = try measureCaptionGlyphs(secondary, screenshot: screenshot, in: app).centerY
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Primary offset \(name): y=\(Int(first)), secondary y=\(Int(second))"
        attachment.lifetime = .keepAlways
        add(attachment)
        return (first, second)
    }

    @MainActor
    // The pinned Apple TV control raises or lowers the current text by two percentage points.
    private func verifyPrimarySubtitleOffset(in app: XCUIApplication, remote: XCUIRemote) async throws
        -> (primary: Double, secondary: Double) {
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        let down = Array(repeating: XCUIRemote.Button.down, count: 8)
        let up = Array(repeating: XCUIRemote.Button.up, count: 8)
        func select(_ item: XCUIElement, _ directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(item, in: app, remote: remote, moving: directions)
        }
        let primary = element("playback.captions.primary")
        let offset = element("playback.primarySubtitleOffset.open")
        XCTAssertTrue(app.staticTexts["playback.subtitleText"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(app.staticTexts["playback.subtitleText"].firstMatch.label, "Original primary glyphs")
        XCTAssertEqual(app.staticTexts["playback.secondarySubtitleText"].firstMatch.label, "Independent secondary cue")
        XCTAssertTrue(offset.waitForExistence(timeout: 5),
                      "The native External Subtitles tab must offer Vertical Offset for the exact selected Jellyfin text track.")

        let secondarySettings = element("playback.captions.secondary.settings")
        let secondaryOffset = element("playback.captions.secondary.offset")
        select(secondarySettings, down + up)
        select(secondaryOffset, down + up)
        let increaseSpacing = element("playback.captions.secondary.offset.increase")
        select(increaseSpacing, down + up)
        remote.press(.select)
        XCTAssertTrue(element("playback.captions.secondary.offset.value").wait(for: \.label, toEqual: "+4%", timeout: 8))
        remote.press(.menu)
        XCTAssertTrue(secondaryOffset.waitForExistence(timeout: 8))
        XCTAssertTrue(secondaryOffset.label.contains("4%") || secondaryOffset.value as? String == "+4%", app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(primary.waitForExistence(timeout: 8))

        let value = element("playback.primarySubtitleOffset.value")
        let raise = element("playback.primarySubtitleOffset.increase")
        let lower = element("playback.primarySubtitleOffset.decrease")
        func open() {
            select(offset, down + up)
            XCTAssertTrue(value.waitForExistence(timeout: 8), app.debugDescription)
        }
        func assertOffset(_ percent: Int) {
            XCTAssertTrue(value.wait(for: \.label, toEqual: "\(percent)%", timeout: 5), app.debugDescription)
        }
        func backToSubtitles() {
            remote.press(.menu)
            XCTAssertTrue(primary.waitForExistence(timeout: 8), "One Back should return to External Subtitles.")
            XCTAssertFalse(value.exists)
        }

        open()
        assertOffset(4)
        let initial = try capturePrimaryCaptionPosition("4% preview", in: app)
        select(raise, down + up)
        assertOffset(6)
        for _ in 0..<15 { remote.press(.select) }
        assertOffset(36)
        XCTAssertFalse(raise.isEnabled, "36% is the upper bound.")
        let raised = try capturePrimaryCaptionPosition("36% preview", in: app)
        XCTAssertGreaterThan(initial.primary - raised.primary, app.frame.height * 0.12)
        XCTAssertEqual(initial.primary - initial.secondary, raised.primary - raised.secondary, accuracy: 3)
        backToSubtitles()
        remote.press(.menu)
        XCTAssertTrue(primary.waitForNonExistence(timeout: 6), "Back from the tab should restore the same video.")
        let raisedVideo = try capturePrimaryCaptionPosition("36% video", in: app)

        app.openTVExternalSubtitles(with: remote)
        open()
        assertOffset(36)
        select(lower, down + up)
        assertOffset(34)
        for _ in 0..<17 { remote.press(.select) }
        assertOffset(0)
        XCTAssertFalse(lower.isEnabled, "0% is the lower bound.")
        let lowered = try capturePrimaryCaptionPosition("0% preview", in: app)
        XCTAssertGreaterThan(lowered.primary - raised.primary, app.frame.height * 0.14)
        select(raise, down + up)
        assertOffset(2)
        backToSubtitles()
        select(secondarySettings, down + up)
        XCTAssertTrue(secondaryOffset.waitForExistence(timeout: 8))
        XCTAssertTrue(secondaryOffset.label.contains("4%") || secondaryOffset.value as? String == "+4%", app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(primary.waitForExistence(timeout: 8))
        return raisedVideo
    }

    @MainActor
    private func openStockCaptionSettings(in app: XCUIApplication, remote: XCUIRemote, signedInAs: String? = nil) {
        openStockPlaybackSetting(in: app, remote: remote, query: "Subtitle Appearance", resultID: "subtitles", signedInAs: signedInAs)
    }

    @MainActor
    private func openStockPlaybackSetting(in app: XCUIApplication, remote: XCUIRemote, query: String,
                                          resultID: String, signedInAs: String? = nil) {
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        let home = element("Home")
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<6 where !home.hasFocus { remote.press(.up) }
        let settings = element("Settings")
        for _ in 0..<6 where !settings.hasFocus { remote.press(.right) }
        XCTAssertTrue(settings.hasFocus, app.debugDescription)
        if !app.navigationBars["Settings"].exists { remote.press(.select) }
        if let signedInAs {
            let exact = app.descendants(matching: .any).matching(NSPredicate(
                format: "label == %@ OR value == %@ OR label == %@", signedInAs, signedInAs, "Signed In As, " + signedInAs)).firstMatch
            XCTAssertTrue(exact.waitForExistence(timeout: 8), "Stock viewer mismatch for \(signedInAs). \(app.debugDescription)")
        }
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        search.typeText(query)
        let result = element("settings.search.result.\(resultID)")
        selectCaptionPaneControl(result, in: app, remote: remote, moving: Array(repeating: .down, count: 8))
    }

    @MainActor
    private func verifySavedPrimaryOffsetInSettings(in app: XCUIApplication, remote: XCUIRemote) {
        XCTAssertTrue(app.buttons["detail.play"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        openStockCaptionSettings(in: app, remote: remote)
        let offset = app.descendants(matching: .any)["settings.captions.verticalOffset"].firstMatch
        for _ in 0..<12 where !offset.exists { remote.press(.down) }
        XCTAssertTrue(offset.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(offset.value as? String == "2%" || offset.label.contains("2%"),
                      "The authorized viewer’s Subtitle Appearance must show the exact player-edited 2%. \(app.debugDescription)")
    }

    @MainActor
    private func prepareCaptionColorsForStockViewer(in app: XCUIApplication, remote: XCUIRemote,
                                                    address: URL, environment: [String: String]) throws {
        let firstName = try XCTUnwrap(environment["MOONFIN_TV_CAPTION_PRIMARY_NAME"])
        let peerName = try XCTUnwrap(environment["MOONFIN_TV_CAPTION_PEER_NAME"])
        let peerID = try XCTUnwrap(environment["MOONFIN_TV_CAPTION_PEER_ID"])
        let originalArguments = app.launchArguments
        let down = Array(repeating: XCUIRemote.Button.down, count: 16)
        let up = Array(repeating: XCUIRemote.Button.up, count: 18)
        func open(for name: String) {
            XCTAssertTrue(app.descendants(matching: .any)["catalog.featured"].firstMatch.waitForExistence(timeout: 12),
                          app.debugDescription)
            openStockCaptionSettings(in: app, remote: remote, signedInAs: name)
        }
        func row(_ titles: [String]) -> XCUIElement {
            let labels = titles.map { title in
                NSPredicate(format: "label == %@ OR label BEGINSWITH %@", title, title + ",")
            }
            return app.cells.matching(NSCompoundPredicate(orPredicateWithSubpredicates: labels)).firstMatch
        }
        func assertValue(_ item: XCUIElement, _ expected: String, _ message: String) {
            XCTAssertTrue(item.waitForExistence(timeout: 8), app.debugDescription)
            if item.value as? String == expected || item.label.hasSuffix(", " + expected) { return }
            selectCaptionPaneControl(item, in: app, remote: remote, moving: down + up)
            let button = app.buttons[expected].firstMatch
            let cell = app.cells[expected].firstMatch
            XCTAssertTrue(cell.waitForExistence(timeout: 5) || button.exists, app.debugDescription)
            XCTAssertTrue((button.exists && button.isSelected) || (cell.exists && cell.isSelected), message + "\n" + app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(item.waitForExistence(timeout: 8), app.debugDescription)
        }
        func choose(_ item: XCUIElement, option: String) {
            selectCaptionPaneControl(item, in: app, remote: remote, moving: down + up)
            let entry = app.cells[option].firstMatch
            let target = entry.waitForExistence(timeout: 2) ? entry : app.buttons[option].firstMatch
            selectCaptionPaneControl(target, in: app, remote: remote, moving: down + up)
            if !item.waitForExistence(timeout: 2) { remote.press(.menu) }
            XCTAssertTrue(item.waitForExistence(timeout: 8), app.debugDescription)
        }
        let fill = row(["Text Fill Color", "Text Color"])
        let background = row(["Background Color", "Background"])
        let size = app.descendants(matching: .any)["settings.captions.textSize"].firstMatch
        let offset = app.descendants(matching: .any)["settings.captions.verticalOffset"].firstMatch

        open(for: firstName)
        assertValue(fill, "White", "A fresh SDR viewer starts with white foreground.")
        choose(fill, option: "Yellow")
        assertValue(fill, "Yellow", "The initial viewer should retain the deliberate yellow selection.")
        let namedBackground = background.label.hasPrefix("Background Color")
        choose(background, option: namedBackground ? "Black" : "100%")
        assertValue(background, namedBackground ? "Black" : "100%", "The initial viewer should retain an opaque black background.")

        app.terminate()
        app.launchArguments = originalArguments + ["-preferredStartupAccount", "jellyfin|\(address.absoluteString)|\(peerID)"]
        app.launch()
        open(for: peerName)
        assertValue(fill, "White", "The separately authenticated Jellyfin viewer should retain white after the first viewer chooses yellow.")
        assertValue(background, "Transparent", "The peer should keep its own default transparent background.")
        assertValue(size, "20", "The peer keeps its fresh size.")
        assertValue(offset, "4%", "The peer keeps its fresh position.")

        app.terminate()
        app.launchArguments = originalArguments
        app.launch()
        open(for: firstName)
        assertValue(fill, "Yellow", "Relaunching the first authenticated viewer should restore its own color.")
        assertValue(background, "Black", "The first viewer should restore its independent background choice.")
        choose(background, option: "Red")
        assertValue(background, "Red", "The native Settings should expose and retain the pinned red background.")
        assertValue(fill, "Yellow", "A background change must preserve the viewer’s yellow fill.")
        assertValue(size, "26", "Palette changes must preserve the viewer’s saved size.")
        assertValue(offset, "12%", "Palette changes must preserve the viewer’s saved vertical offset.")
        app.terminate()
        app.launch()
    }

    private enum StockVideoFraming { case fit, zoomToFill, stretch }

    @MainActor
    private func measureStockVideoFraming(_ name: String, mode: StockVideoFraming, in app: XCUIApplication,
                                          preservesCaptions: Bool = true) throws {
        if preservesCaptions {
            XCTAssertEqual(app.staticTexts["playback.subtitleText"].label, "Original primary glyphs")
            XCTAssertEqual(app.staticTexts["playback.secondarySubtitleText"].label, "Independent secondary cue")
        }
        let screenshot = XCUIScreen.main.screenshot()
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let width = 192
        let height = 108
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        var marker = CGRect.null
        var red = 0
        var visibleEdges = 0
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 4
                let r = pixels[index], g = pixels[index+1], b = pixels[index+2]
                if (65..<127).contains(x), (26..<82).contains(y), g > 130 && r < 90 && b < 100 {
                    marker = marker.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
                if (55..<137).contains(x), (y < 14 || y >= 94), r > 135 && g < 80 && b < 85 { red += 1 }
                if (x < 16 || x >= 176), (26..<82).contains(y), b > 65 && r < 60 && g < 75 { visibleEdges += 1 }
            }
        }
        let proof = XCTAttachment(screenshot: screenshot)
        proof.name = "Video framing \(name): marker \(marker.width)x\(marker.height), stripes \(red), visible edge \(visibleEdges)"
        proof.lifetime = .keepAlways
        add(proof)
        XCTAssertEqual(marker.width, mode == .fit ? 22.5 : 30, accuracy: 3.5)
        XCTAssertEqual(marker.height, mode == .zoomToFill ? 30 : 22.5, accuracy: 3.5)
        if mode == .fit { XCTAssertLessThan(visibleEdges, 40, "Fit must preserve the pillarbox matte.") }
        else { XCTAssertGreaterThan(visibleEdges, 1_000, "Filled modes must paint the frame edges.") }
        if mode == .zoomToFill { XCTAssertLessThan(red, 30, "Zoom to Fill must crop off the red source stripes.") }
        else { XCTAssertGreaterThan(red, 350, "Fit and Stretch must keep the complete source frame.") }
    }

    @MainActor
    private func openStockVideoZoom(in app: XCUIApplication, remote: XCUIRemote,
                                    focusOptions: () -> Void) -> XCUIElement {
        let zoom = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Zoom Mode")).firstMatch
        focusOptions()
        remote.press(.select)
        XCTAssertTrue(zoom.waitForExistence(timeout: 6),
                      "The native Playback Options must expose the reference Zoom Mode action. \(app.debugDescription)")
        return zoom
    }

    @MainActor
    private func selectStockVideoZoom(in app: XCUIApplication, remote: XCUIRemote, focusOptions: () -> Void) {
        let zoom = openStockVideoZoom(in: app, remote: remote, focusOptions: focusOptions)
        selectCaptionPaneControl(zoom, in: app, remote: remote, moving: Array(repeating: .down, count: 6))
        XCTAssertTrue(zoom.waitForNonExistence(timeout: 8))
    }

    @MainActor
    private func verifyStockVideoFraming(in app: XCUIApplication, remote: XCUIRemote,
                                         focusOptions: () -> Void) throws {
        try measureStockVideoFraming("Fit", mode: .fit, in: app)
        let cycle: [(String, StockVideoFraming)] = [("Zoom to Fill", .zoomToFill), ("Stretch", .stretch), ("Fit restored by cycling", .fit)]
        for (name, mode) in cycle {
            selectStockVideoZoom(in: app, remote: remote, focusOptions: focusOptions)
            try measureStockVideoFraming(name, mode: mode, in: app)
        }
        selectStockVideoZoom(in: app, remote: remote, focusOptions: focusOptions)
        let zoom = openStockVideoZoom(in: app, remote: remote, focusOptions: focusOptions)
        remote.press(.menu)
        XCTAssertTrue(zoom.waitForNonExistence(timeout: 8), "One Back cancels the menu and keeps the same player.")
        XCTAssertTrue(app.playerCloseControl.exists)
        try measureStockVideoFraming("Zoom to Fill retained after Back", mode: .zoomToFill, in: app)
    }

    @MainActor
    private func verifyStockVideoFramingDefaultInSettings(in app: XCUIApplication, remote: XCUIRemote) {
        XCTAssertTrue(app.buttons["detail.play"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        openStockPlaybackSetting(in: app, remote: remote, query: "Player Zoom Mode", resultID: "player-zoom-mode")
        let fit = app.buttons["Fit"].firstMatch
        let stretch = app.cells["Stretch"].firstMatch
        XCTAssertTrue(fit.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(fit.isSelected, "The native session’s Zoom to Fill must leave the saved Fit default in Settings.")
        selectCaptionPaneControl(stretch, in: app, remote: remote, moving: [.down, .down, .down, .up])
        XCTAssertTrue(app.buttons["Stretch"].firstMatch.isSelected, app.debugDescription)
    }

    @MainActor
    private func verifyStockSecondaryCaptionSpacing(in app: XCUIApplication, remote: XCUIRemote, isPeer: Bool) throws
        -> StockCaptionSpacing {
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        let root = element("playback.captions.primary")
        let settings = element("playback.captions.secondary.settings")
        let spacing = element("playback.captions.secondary.offset")
        let value = element("playback.captions.secondary.offset.value")
        let increase = element("playback.captions.secondary.offset.increase")
        let decrease = element("playback.captions.secondary.offset.decrease")
        let directions = Array(repeating: XCUIRemote.Button.down, count: 12) + Array(repeating: .up, count: 12)
        let name = isPeer ? "Peer" : "Original viewer"
        func captureOrdinaryVideo(_ label: String) throws -> StockCaptionSpacing {
            remote.press(.menu)
            XCTAssertTrue(root.waitForNonExistence(timeout: 8) && app.playerCloseControl.exists, app.debugDescription)
            return try captureStockSecondarySpacing(label, in: app, greenSecondary: !isPeer)
        }
        func edit(from: String, raising: Bool, to steps: [String]) throws -> StockCaptionSpacing {
            app.openTVExternalSubtitles(with: remote)
            selectCaptionPaneControl(settings, in: app, remote: remote, moving: directions)
            selectCaptionPaneControl(spacing, in: app, remote: remote, moving: directions)
            XCTAssertTrue(value.waitForExistence(timeout: 8),
                          "The native secondary Vertical Offset must offer the pinned directional controls. \(app.debugDescription)")
            XCTAssertTrue(value.wait(for: \.label, toEqual: from, timeout: 6), app.debugDescription)
            let action = raising ? increase : decrease
            for (index, expected) in steps.enumerated() {
                if index == 0 { selectCaptionPaneControl(action, in: app, remote: remote, moving: directions) }
                else { remote.press(.select) }
                XCTAssertTrue(value.wait(for: \.label, toEqual: expected, timeout: 8), app.debugDescription)
            }
            let last = try XCTUnwrap(steps.last)
            if last == "+6%" { XCTAssertFalse(increase.isEnabled) }
            if last == "Default" { XCTAssertFalse(decrease.isEnabled) }
            remote.press(.menu)
            XCTAssertTrue(spacing.waitForExistence(timeout: 8) && !value.exists, "One Back restores the same secondary settings.")
            XCTAssertTrue(spacing.label.contains(last) || spacing.value as? String == last, app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(root.waitForExistence(timeout: 8), "One Back restores the same native subtitle tab.")
            return try captureOrdinaryVideo("\(name) \(last)")
        }
        let legacy = try captureOrdinaryVideo("\(name) legacy +5%")
        func assertOptics(_ sample: StockCaptionSpacing, at fraction: Double) {
            // The caption overlay uses the tvOS safe area, with 60 points reserved at each vertical edge.
            let captionViewportHeight = app.frame.height - 120
            let delta = captionViewportHeight * (fraction - 0.05)
            XCTAssertEqual(sample.primaryY, legacy.primaryY, accuracy: 3)
            XCTAssertEqual(sample.primaryPixels, legacy.primaryPixels, accuracy: 65)
            XCTAssertEqual(sample.secondaryPixels, legacy.secondaryPixels, accuracy: 85)
            XCTAssertEqual(sample.gap - legacy.gap, delta, accuracy: 4)
            XCTAssertEqual(legacy.secondaryY - sample.secondaryY, delta, accuracy: 4,
                           "Only the secondary glyphs should move by the selected fraction of player height.")
        }
        let final: StockCaptionSpacing
        if isPeer {
            let upper = try edit(from: "+5%", raising: true, to: ["+6%"])
            assertOptics(upper, at: 0.06)
            final = try edit(from: "+6%", raising: false, to: ["+4%", "+2%", "Default"])
            assertOptics(final, at: 0)
        } else {
            let rounded = try edit(from: "+5%", raising: false, to: ["+4%"])
            assertOptics(rounded, at: 0.04)
            let zero = try edit(from: "+4%", raising: false, to: ["+2%", "Default"])
            assertOptics(zero, at: 0)
            final = try edit(from: "Default", raising: true, to: ["+2%", "+4%", "+6%"])
            assertOptics(final, at: 0.06)
        }
        app.openTVExternalSubtitles(with: remote)
        return final
    }

    private struct StockCaptionSpacing {
        let primaryPixels: Int
        let primaryY: Double
        let secondaryPixels: Int
        let secondaryY: Double
        let gap: CGFloat
    }

    @MainActor
    private func captureStockSecondarySpacing(_ name: String, in app: XCUIApplication, greenSecondary: Bool) throws -> StockCaptionSpacing {
        let primary = app.staticTexts["playback.subtitleText"].firstMatch
        let secondary = app.staticTexts["playback.secondarySubtitleText"].firstMatch
        XCTAssertEqual(primary.label, "Original primary glyphs")
        XCTAssertEqual(secondary.label, "Independent secondary cue")
        XCTAssertGreaterThan(primary.frame.midY, app.frame.midY, "Measure actual bottom captions after leaving the AVKit preview.")
        let screenshot = XCUIScreen.main.screenshot()
        let first = try measureCaptionGlyphs(primary, screenshot: screenshot, in: app)
        let second = try measureCaptionGlyphs(secondary, screenshot: screenshot, in: app, green: greenSecondary)
        let gap = primary.frame.minY - secondary.frame.maxY
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Secondary spacing \(name): primary \(first.pixels) y=\(Int(first.centerY.rounded())), secondary \(second.pixels) y=\(Int(second.centerY.rounded())), gap \(Int(gap.rounded()))"
        attachment.lifetime = .keepAlways
        add(attachment)
        return StockCaptionSpacing(primaryPixels: first.pixels, primaryY: first.centerY, secondaryPixels: second.pixels,
                                   secondaryY: second.centerY, gap: gap)
    }

    @MainActor
    private func verifyStockSecondaryCaptionSize(in app: XCUIApplication, remote: XCUIRemote) throws
        -> (initial: StockDualGlyphs, final: StockDualGlyphs) {
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        let root = element("playback.captions.primary")
        let settings = element("playback.captions.secondary.settings")
        let size = element("playback.captions.secondary.size.open")
        let secondaryValue = element("playback.captions.secondary.size.value")
        let reduceSecondary = element("playback.captions.secondary.size.decrease")
        let enlargeSecondary = element("playback.captions.secondary.size.increase")
        let primarySize = element("playback.primarySubtitleSize.open")
        let primaryValue = element("playback.primarySubtitleSize.value")
        let enlargePrimary = element("playback.primarySubtitleSize.increase")
        let down = Array(repeating: XCUIRemote.Button.down, count: 12)
        let up = Array(repeating: XCUIRemote.Button.up, count: 12)
        func openSecondary() {
            selectCaptionPaneControl(settings, in: app, remote: remote, moving: down + up)
            XCTAssertTrue(size.waitForExistence(timeout: 8),
                          "The native secondary Subtitle Size must expose the pinned relative controls. \(app.debugDescription)")
            selectCaptionPaneControl(size, in: app, remote: remote, moving: down + up)
            XCTAssertTrue(secondaryValue.waitForExistence(timeout: 8), app.debugDescription)
        }
        func backFromSecondary() {
            remote.press(.menu)
            XCTAssertTrue(size.waitForExistence(timeout: 8) && !secondaryValue.exists, "One Back restores the secondary settings.")
            let spacing = element("playback.captions.secondary.offset")
            XCTAssertTrue(spacing.label.contains("4%") || spacing.value as? String == "+4%", app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(root.waitForExistence(timeout: 8) && settings.exists, "One more Back restores the same native subtitle tab.")
        }
        func assertValue(_ element: XCUIElement, _ value: String) {
            XCTAssertTrue(element.wait(for: \.label, toEqual: value, timeout: 8), app.debugDescription)
        }
        func growPrimary(from initial: Int, to desired: Int) {
            selectCaptionPaneControl(primarySize, in: app, remote: remote, moving: down + up)
            assertValue(primaryValue, String(initial))
            for current in stride(from: initial + 2, through: desired, by: 2) {
                selectCaptionPaneControl(enlargePrimary, in: app, remote: remote, moving: down + up)
                assertValue(primaryValue, String(current))
            }
            remote.press(.menu)
            XCTAssertTrue(primarySize.waitForExistence(timeout: 8) && !primaryValue.exists, app.debugDescription)
        }

        let baseline = try captureStockDualGlyphs("Primary 20, Default", in: app, greenSecondary: true)
        XCTAssertGreaterThan(baseline.gap, app.frame.height * 0.025, "The independently saved 4% gap must be visible.")
        openSecondary()
        assertValue(secondaryValue, "Default")
        selectCaptionPaneControl(reduceSecondary, in: app, remote: remote, moving: down + up)
        assertValue(secondaryValue, "-10%")
        for value in stride(from: -20, through: -50, by: -10) {
            remote.press(.select)
            assertValue(secondaryValue, "\(value)%")
        }
        XCTAssertFalse(reduceSecondary.isEnabled)
        backFromSecondary()
        let minimum = try captureStockDualGlyphs("Primary 20, -50% clamps to 12", in: app, greenSecondary: true)
        XCTAssertEqual(minimum.primaryPixels, baseline.primaryPixels, accuracy: 85)
        XCTAssertLessThan(minimum.secondaryPixels, Int(Double(baseline.secondaryPixels) * 0.70))

        openSecondary()
        assertValue(secondaryValue, "-50%")
        selectCaptionPaneControl(enlargeSecondary, in: app, remote: remote, moving: down + up)
        assertValue(secondaryValue, "-40%")
        for value in stride(from: -30, through: 50, by: 10) {
            remote.press(.select)
            assertValue(secondaryValue, value == 0 ? "Default" : (value > 0 ? "+" : "") + "\(value)%")
        }
        XCTAssertFalse(enlargeSecondary.isEnabled)
        backFromSecondary()
        let larger = try captureStockDualGlyphs("Primary 20, +50% resolves to 30", in: app, greenSecondary: true)
        XCTAssertEqual(larger.primaryPixels, baseline.primaryPixels, accuracy: 85)
        XCTAssertGreaterThan(larger.secondaryPixels, Int(Double(baseline.secondaryPixels) * 1.45))

        growPrimary(from: 20, to: 32)
        let ceiling = try captureStockDualGlyphs("Primary 32, +50% reaches 48", in: app, greenSecondary: true)
        XCTAssertGreaterThan(ceiling.primaryPixels, Int(Double(baseline.primaryPixels) * 1.6))
        XCTAssertGreaterThan(ceiling.secondaryPixels, Int(Double(larger.secondaryPixels) * 1.6))
        growPrimary(from: 32, to: 36)
        let clamped = try captureStockDualGlyphs("Primary 36, +50% stays at 48", in: app, greenSecondary: true)
        XCTAssertGreaterThan(clamped.primaryPixels, Int(Double(ceiling.primaryPixels) * 1.13))
        XCTAssertEqual(clamped.secondaryPixels, ceiling.secondaryPixels, accuracy: 115)
        XCTAssertEqual(clamped.secondaryWidth, ceiling.secondaryWidth, accuracy: 3)
        XCTAssertEqual(clamped.secondaryHeight, ceiling.secondaryHeight, accuracy: 3)
        for sample in [minimum, larger, ceiling, clamped] { XCTAssertEqual(sample.gap, baseline.gap, accuracy: 4) }
        return (baseline, clamped)
    }

    private struct StockDualGlyphs {
        let primaryPixels: Int
        let secondaryPixels: Int
        let secondaryWidth: CGFloat
        let secondaryHeight: CGFloat
        let gap: CGFloat
    }

    @MainActor
    private func captureStockDualGlyphs(_ name: String, in app: XCUIApplication, greenSecondary: Bool) throws -> StockDualGlyphs {
        let primary = app.staticTexts["playback.subtitleText"].firstMatch
        let secondary = app.staticTexts["playback.secondarySubtitleText"].firstMatch
        XCTAssertEqual(primary.label, "Original primary glyphs")
        XCTAssertEqual(secondary.label, "Independent secondary cue")
        let screenshot = XCUIScreen.main.screenshot()
        let first = try measureCaptionGlyphs(primary, screenshot: screenshot, in: app).pixels
        let second = try measureCaptionGlyphs(secondary, screenshot: screenshot, in: app, green: greenSecondary).pixels
        let gap = primary.frame.minY - secondary.frame.maxY
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Secondary size \(name): primary \(first), secondary \(second), gap \(gap)"
        attachment.lifetime = .keepAlways
        add(attachment)
        return StockDualGlyphs(primaryPixels: first, secondaryPixels: second, secondaryWidth: secondary.frame.width,
                               secondaryHeight: secondary.frame.height, gap: gap)
    }

    @MainActor
    private func verifyStockSecondaryCaptionPalette(in app: XCUIApplication, remote: XCUIRemote) throws {
        let root = app.descendants(matching: .any)["playback.captions.primary"].firstMatch
        let settings = app.descendants(matching: .any)["playback.captions.secondary.settings"].firstMatch
        let color = app.descendants(matching: .any)["playback.captions.secondary.foreground"].firstMatch
        let directions = Array(repeating: XCUIRemote.Button.down, count: 10) + Array(repeating: .up, count: 10)
        func choose(_ value: String, id: String) {
            selectCaptionPaneControl(settings, in: app, remote: remote, moving: directions)
            XCTAssertTrue(color.waitForExistence(timeout: 8), "The native secondary Text Fill Color must expose the reference palette. \(app.debugDescription)")
            selectCaptionPaneControl(color, in: app, remote: remote, moving: directions)
            let entry = app.descendants(matching: .any)["playback.captions.secondary.foreground.\(id)"].firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 8), app.debugDescription)
            selectCaptionPaneControl(entry, in: app, remote: remote, moving: directions)
            remote.press(.menu)
            XCTAssertTrue(entry.waitForNonExistence(timeout: 8) && color.exists, "One Back restores the same secondary settings.")
            XCTAssertTrue(color.label.contains(value) || color.value as? String == value, app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(root.waitForExistence(timeout: 8) && settings.exists, "One further Back restores the same AVKit subtitles tab.")
        }
        try assertStockCaptionFill("Original secondary follows primary", primary: "yellow", secondary: "yellow", in: app)
        choose("Green", id: "green")
        try assertStockCaptionFill("Secondary green, primary unchanged", primary: "yellow", secondary: "green", in: app)
        choose("Default", id: "default")
        try assertStockCaptionFill("Default follows the active primary", primary: "yellow", secondary: "yellow", in: app)
        choose("Green", id: "green")
    }

    @MainActor
    private func assertStockCaptionFill(_ label: String, primary: String, secondary: String, in app: XCUIApplication) throws {
        let first = app.staticTexts["playback.subtitleText"].firstMatch
        let second = app.staticTexts["playback.secondarySubtitleText"].firstMatch
        XCTAssertEqual(first.label, "Original primary glyphs")
        XCTAssertEqual(second.label, "Independent secondary cue")
        let screenshot = XCUIScreen.main.screenshot()
        let image = try XCTUnwrap(screenshot.image.cgImage)
        func fills(in element: XCUIElement) throws -> [String: Int] {
            let frame = element.frame.offsetBy(dx: -app.frame.minX, dy: -app.frame.minY)
            let scaleX = CGFloat(image.width) / app.frame.width
            let scaleY = CGFloat(image.height) / app.frame.height
            let bounds = CGRect(x: frame.minX * scaleX, y: frame.minY * scaleY, width: frame.width * scaleX,
                                height: frame.height * scaleY).integral
            let crop = try XCTUnwrap(image.cropping(to: bounds))
            let width = crop.width, height = crop.height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            XCTAssertTrue(drawn)
            var counts = ["white": 0, "yellow": 0, "green": 0]
            for index in stride(from: 0, to: pixels.count, by: 4) {
                let r = pixels[index], g = pixels[index+1], b = pixels[index+2]
                if r > 170 && g > 160 && b > 170 { counts["white", default: 0] += 1 }
                if r > 170 && g > 160 && b < 105 { counts["yellow", default: 0] += 1 }
                if r < 100 && g > 160 && b < 105 { counts["green", default: 0] += 1 }
            }
            return counts
        }
        let firstFill = try fills(in: first)
        let secondFill = try fills(in: second)
        let proof = XCTAttachment(screenshot: screenshot)
        proof.name = "Secondary fill \(label): primary \(primary) \(firstFill[primary, default: 0]), secondary \(secondary) \(secondFill[secondary, default: 0])"
        proof.lifetime = .keepAlways
        add(proof)
        XCTAssertGreaterThan(firstFill[primary, default: 0], 115, "Primary glyphs must retain their own actual color.")
        XCTAssertGreaterThan(secondFill[secondary, default: 0], 115, "Only the secondary glyphs must follow the chosen fill.")
        for color in ["white", "yellow", "green"] {
            if color != primary { XCTAssertLessThan(firstFill[color, default: 0], 65) }
            if color != secondary { XCTAssertLessThan(secondFill[color, default: 0], 65) }
        }
    }

    @MainActor
    private func verifyStockCaptionColors(in app: XCUIApplication) throws {
        let first = app.staticTexts["playback.subtitleText"].firstMatch
        let second = app.staticTexts["playback.secondarySubtitleText"].firstMatch
        XCTAssertEqual(first.label, "Original primary glyphs")
        XCTAssertEqual(second.label, "Independent secondary cue")
        let screenshot = XCUIScreen.main.screenshot()
        let image = try XCTUnwrap(screenshot.image.cgImage)
        func region(_ cue: XCUIElement) throws -> (yellow: Int, cyan: Int, red: Int) {
            let frame = cue.frame.offsetBy(dx: -app.frame.minX, dy: -app.frame.minY)
            let x = CGFloat(image.width) / app.frame.width
            let y = CGFloat(image.height) / app.frame.height
            let area = CGRect(x: frame.minX*x, y: frame.minY*y, width: frame.width*x, height: frame.height*y).integral
            let crop = try XCTUnwrap(image.cropping(to: area), "The original-clock glyphs must be visible in the video.")
            let width = crop.width
            let height = crop.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            XCTAssertTrue(drawn)
            var colors = (yellow: 0, cyan: 0, red: 0)
            for i in stride(from: 0, to: bytes.count, by: 4) {
                let r = bytes[i], g = bytes[i + 1], b = bytes[i + 2]
                if r > 180 && g > 155 && b < 90 { colors.yellow += 1 }
                if r < 90 && g > 155 && b > 170 { colors.cyan += 1 }
                if r > 180 && g < 70 && b < 70 { colors.red += 1 }
            }
            return colors
        }
        let primary = try region(first)
        let secondary = try region(second)
        XCTAssertGreaterThan(primary.yellow, 150, "The rendered English glyphs should use the saved yellow fill.")
        XCTAssertGreaterThan(primary.red, 200, "A painted red caption box should be visible on the real stock frame.")
        XCTAssertGreaterThan(secondary.cyan, 100, "The separately selected French cue must keep its explicit cyan override.")
        XCTAssertLessThan(secondary.yellow, 20)
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Stock caption colors primary yellow \(primary.yellow) red \(primary.red) secondary cyan \(secondary.cyan)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    // The pinned Apple TV player adjusts primary Size by two in the active output profile.
    private func verifyPrimarySubtitleSize(in app: XCUIApplication, remote: XCUIRemote) throws {
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        let down = Array(repeating: XCUIRemote.Button.down, count: 7)
        let up = Array(repeating: XCUIRemote.Button.up, count: 7)
        func select(_ item: XCUIElement, _ directions: [XCUIRemote.Button]) {
            selectCaptionPaneControl(item, in: app, remote: remote, moving: directions)
        }
        let primary = element("playback.captions.primary")
        let secondary = element("playback.captions.secondary")
        let size = element("playback.primarySubtitleSize.open")
        let cue = app.staticTexts["playback.subtitleText"].firstMatch
        let secondCue = app.staticTexts["playback.secondarySubtitleText"].firstMatch
        XCTAssertTrue(cue.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(cue.label, "Original primary glyphs")
        XCTAssertEqual(secondCue.label, "Independent secondary cue")
        XCTAssertTrue(size.waitForExistence(timeout: 5),
                      "The native External Subtitles tab must offer Subtitle Size for the exact selected Jellyfin text track.")
        let value = element("playback.primarySubtitleSize.value")
        let larger = element("playback.primarySubtitleSize.increase")
        let smaller = element("playback.primarySubtitleSize.decrease")
        func open() {
            select(size, down + up)
            XCTAssertTrue(value.waitForExistence(timeout: 8), app.debugDescription)
        }
        func assertSize(_ number: Int) {
            XCTAssertTrue(value.wait(for: \.label, toEqual: String(number), timeout: 5), app.debugDescription)
        }
        func capture(_ name: String) throws -> Int {
            XCTAssertEqual(cue.label, "Original primary glyphs")
            XCTAssertEqual(secondCue.label, "Independent secondary cue")
            let screenshot = XCUIScreen.main.screenshot()
            let ink = try measureCaptionGlyphs(cue, screenshot: screenshot, in: app).pixels
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = "Primary subtitle \(name): \(ink) bright glyph pixels"
            attachment.lifetime = .keepAlways
            add(attachment)
            return ink
        }

        open()
        assertSize(20)
        let normal = try capture("20")
        for number in [22, 24, 26, 28] {
            select(larger, down + up)
            assertSize(number)
        }
        let grown = try capture("28")
        XCTAssertGreaterThan(grown, Int(Double(normal) * 1.22), "Changing size must enlarge the actual presented glyphs.")
        remote.press(.menu)
        XCTAssertTrue(size.waitForExistence(timeout: 8), "One Back should return to the same External Subtitles tab.")
        XCTAssertFalse(value.exists)
        open()
        assertSize(28)
        for number in [26, 24, 22, 20] {
            select(smaller, up + down)
            assertSize(number)
        }
        let restored = try capture("20 restored")
        XCTAssertEqual(Double(restored), Double(normal), accuracy: max(25, Double(normal) * 0.09))
        remote.press(.menu)
        XCTAssertTrue(primary.waitForExistence(timeout: 8))
        XCTAssertFalse(value.exists)
        XCTAssertTrue(secondary.exists)
    }

    @MainActor
    // Translates the reference AVKit secondary delay steps and its original-clock cue ruler.
    private func verifyStockSecondaryTiming(in app: XCUIApplication, remote: XCUIRemote, originalTicks: Int64) throws {
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        let root = element("playback.captions.primary")
        let settings = element("playback.captions.secondary.settings")
        let primaryText = app.staticTexts["playback.subtitleText"].firstMatch
        let secondaryText = app.staticTexts["playback.secondarySubtitleText"].firstMatch
        let primaryPanel = "playback.primarySubtitleDelay"
        let secondaryPanel = "playback.secondarySubtitleDelay"
        let directions = Array(repeating: XCUIRemote.Button.down, count: 9) + Array(repeating: .up, count: 9)
        let originalIndex = Int(floor((Double(originalTicks) / 10_000 - 8_017) / 100))

        func cue(_ label: String, _ index: Int) -> String { "\(label) cue \(String(format: "%03d", index))" }
        func assertCaption(_ target: XCUIElement, _ label: String) {
            XCTAssertTrue(target.wait(for: \.label, toEqual: label, timeout: 8), app.debugDescription)
        }
        func select(_ target: XCUIElement) {
            selectCaptionPaneControl(target, in: app, remote: remote, moving: directions)
        }
        func adjust(_ prefix: String, _ action: String) {
            let target = element("\(prefix).\(action)")
            let controls = ["earlierLarge", "earlier", "reset", "later", "laterLarge", "done"].map { element("\(prefix).\($0)") }
            XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<9 where !target.hasFocus {
                guard let focused = controls.first(where: { $0.exists && $0.hasFocus }) else {
                    remote.press(.down)
                    continue
                }
                if abs(target.frame.midY - focused.frame.midY) > 28 {
                    remote.press(target.frame.midY > focused.frame.midY ? .down : .up)
                } else {
                    remote.press(target.frame.midX > focused.frame.midX ? .right : .left)
                }
            }
            XCTAssertTrue(target.hasFocus, app.debugDescription)
            remote.press(.select)
        }
        func showSecondarySettings() {
            select(settings)
            for (id, value) in [("foreground", "Green"), ("size.open", "+20%"), ("offset", "+4%")] {
                let row = element("playback.captions.secondary.\(id)")
                XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(row.label.contains(value) || row.value as? String == value, app.debugDescription)
            }
        }
        let openDelay = element("\(secondaryPanel).open")
        let value = element("\(secondaryPanel).value")
        let ruler = element("\(secondaryPanel).timeline")
        func leaveSecondaryDelay() {
            remote.press(.menu)
            XCTAssertTrue(openDelay.waitForExistence(timeout: 8) && !value.exists, "One Back restores Secondary Subtitle Settings.")
            remote.press(.menu)
            XCTAssertTrue(root.waitForExistence(timeout: 8), "One further Back restores the native subtitle tab.")
        }
        func sample(_ label: String, secondaryIndex: Int) throws -> (primaryPixels: Int, primaryY: Double, gap: CGFloat) {
            assertCaption(primaryText, cue("Primary", originalIndex - 1))
            assertCaption(secondaryText, cue("Secondary", secondaryIndex))
            let image = XCUIScreen.main.screenshot()
            let primary = try measureCaptionGlyphs(primaryText, screenshot: image, in: app)
            let secondary = try measureCaptionGlyphs(secondaryText, screenshot: image, in: app, green: true)
            let gap = primaryText.frame.minY - secondaryText.frame.maxY
            let receipt = XCTAttachment(screenshot: image)
            receipt.name = "Secondary timing \(label): primary \(primary.pixels) y=\(Int(primary.centerY.rounded())), secondary \(secondary.pixels) y=\(Int(secondary.centerY.rounded())), gap \(Int(gap.rounded()))"
            receipt.lifetime = .keepAlways
            add(receipt)
            return (primary.pixels, primary.centerY, gap)
        }

        assertCaption(primaryText, cue("Primary", originalIndex))
        assertCaption(secondaryText, cue("Secondary", originalIndex))
        select(element("\(primaryPanel).open"))
        adjust(primaryPanel, "later")
        XCTAssertEqual(element("\(primaryPanel).value").label, "+100 ms")
        remote.press(.menu)
        XCTAssertTrue(root.waitForExistence(timeout: 8), app.debugDescription)
        showSecondarySettings()
        XCTAssertTrue(openDelay.waitForExistence(timeout: 8),
                      "The native secondary Delay must open the reference adjustment panel and cue ruler.")
        select(openDelay)

        let cases: [(String?, Int)] = [(nil, 0), ("later", 100), ("reset", 0), ("earlier", -100), ("reset", 0),
                     ("laterLarge", 500), ("reset", 0), ("earlierLarge", -500), ("reset", 0)]
        var unchanged: (primaryPixels: Int, primaryY: Double, gap: CGFloat)?
        for (number, state) in cases.enumerated() {
            let (action, milliseconds) = state
            if let action { adjust(secondaryPanel, action) }
            let label = (milliseconds > 0 ? "+" : "") + "\(milliseconds) ms"
            XCTAssertTrue(value.wait(for: \.label, toEqual: label, timeout: 6), app.debugDescription)
            let secondaryIndex = originalIndex - milliseconds / 100
            let expectedCue = cue("Secondary", secondaryIndex)
            let cueMatches = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expectedCue), object: ruler)
            XCTAssertEqual(XCTWaiter.wait(for: [cueMatches], timeout: 6), .completed, app.debugDescription)
            let captured = try sample("\(number) \(label)", secondaryIndex: secondaryIndex)
            if let unchanged {
                XCTAssertEqual(captured.primaryPixels, unchanged.primaryPixels, accuracy: 65)
                XCTAssertEqual(captured.primaryY, unchanged.primaryY, accuracy: 3)
                XCTAssertEqual(captured.gap, unchanged.gap, accuracy: 3)
            } else {
                unchanged = captured
            }
        }
        leaveSecondaryDelay()
        remote.press(.menu)
        XCTAssertTrue(root.waitForNonExistence(timeout: 8) && app.playerCloseControl.exists, app.debugDescription)
        XCTAssertGreaterThan(primaryText.frame.midY, app.frame.midY)
        _ = try sample("ordinary video after reset", secondaryIndex: originalIndex)
        app.openTVExternalSubtitles(with: remote)

        showSecondarySettings()
        select(openDelay)
        adjust(secondaryPanel, "later")
        leaveSecondaryDelay()
        select(element("playback.captions.secondary"))
        select(element("playback.captions.secondary.off"))
        if !root.waitForExistence(timeout: 2) { remote.press(.menu) }
        XCTAssertTrue(root.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(secondaryText.waitForNonExistence(timeout: 6))
        assertCaption(primaryText, cue("Primary", originalIndex - 1))
        showSecondarySettings()
        select(openDelay)
        XCTAssertTrue(value.wait(for: \.label, toEqual: "+100 ms", timeout: 6))
        XCTAssertFalse(ruler.exists, "Off retains the session adjustment and has no selected cues to preview.")
        adjust(secondaryPanel, "reset")
        XCTAssertTrue(value.wait(for: \.label, toEqual: "0 ms", timeout: 6))
        leaveSecondaryDelay()
        select(element("\(primaryPanel).open"))
        XCTAssertTrue(element("\(primaryPanel).value").wait(for: \.label, toEqual: "+100 ms", timeout: 6))
        remote.press(.menu)
        XCTAssertTrue(root.waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    // Translates the reference cue ruler's 100 ms adjustment and the subtitle-session delay separation.
    private func verifyPrimarySubtitleDelay(in app: XCUIApplication, remote: XCUIRemote, originalTicks: Int64,
                                            primaryIndex: Int, secondaryIndex: Int,
                                            requireSubtitle: (Int) async throws -> Void) async throws {
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func focused(_ target: XCUIElement) -> Bool {
            guard target.exists else { return false }
            let matchingRows = app.cells.matching(NSPredicate(format: "label == %@", target.label))
            return target.hasFocus || matchingRows.allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(.button, identifier: target.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        func select(_ target: XCUIElement, moving directions: [XCUIRemote.Button]) {
            XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
            for direction in directions {
                if focused(target) { break }
                remote.press(direction)
            }
            XCTAssertTrue(focused(target), app.debugDescription)
            remote.press(.select)
        }
        let down = Array(repeating: XCUIRemote.Button.down, count: 7)
        let up = Array(repeating: XCUIRemote.Button.up, count: 7)
        let primary = element("playback.captions.primary")
        let delay = element("playback.primarySubtitleDelay.open")
        let secondary = element("playback.captions.secondary")
        let secondarySettings = element("playback.captions.secondary.settings")
        let value = element("playback.primarySubtitleDelay.value")
        let ruler = element("playback.primarySubtitleDelay.timeline")
        let earlier = element("playback.primarySubtitleDelay.earlier")
        let later = element("playback.primarySubtitleDelay.later")
        let reset = element("playback.primarySubtitleDelay.reset")
        let off = element("playback.captions.primary.off")

        func adjust(_ target: XCUIElement, prefix: String = "playback.primarySubtitleDelay") {
            let controls = ["earlier", "later", "reset", "earlierLarge", "laterLarge", "done"].map { element("\(prefix).\($0)") }
            XCTAssertTrue(target.exists, app.debugDescription)
            for _ in 0..<7 {
                if focused(target) { break }
                guard let current = controls.first(where: focused) else { remote.press(.down); continue }
                if abs(target.frame.midY - current.frame.midY) > 28 {
                    remote.press(target.frame.midY > current.frame.midY ? .down : .up)
                } else {
                    remote.press(target.frame.midX > current.frame.midX ? .right : .left)
                }
            }
            XCTAssertTrue(focused(target), app.debugDescription)
            remote.press(.select)
        }

        func assertCue(_ index: Int) {
            let matches = NSPredicate(format: "value == %@", "Original cue \(index)")
            let expectation = XCTNSPredicateExpectation(predicate: matches, object: ruler)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed, app.debugDescription)
        }

        func choosePrimary(_ choice: XCUIElement) {
            select(primary, moving: up + down)
            select(choice, moving: down + up)
            if !primary.waitForExistence(timeout: 2) { remote.press(.menu) }
            XCTAssertTrue(primary.waitForExistence(timeout: 8), app.debugDescription)
        }
        XCTAssertFalse(delay.exists, "Primary Delay should stay hidden when the playing edition's subtitles are Off.")
        choosePrimary(element("playback.captions.primary.external.\(primaryIndex)"))
        try await requireSubtitle(primaryIndex)
        XCTAssertTrue(delay.waitForExistence(timeout: 8), "A selected and loaded Jellyfin text subtitle should expose its primary Delay in the native tab.")

        select(secondary, moving: down + up)
        select(element("playback.captions.secondary.\(secondaryIndex)"), moving: down + up)
        if !primary.waitForExistence(timeout: 2) { remote.press(.menu) }
        XCTAssertTrue(primary.waitForExistence(timeout: 8), app.debugDescription)
        try await requireSubtitle(secondaryIndex)

        select(secondarySettings, moving: down + up)
        let secondaryPrefix = "playback.secondarySubtitleDelay"
        let secondaryDelay = element("\(secondaryPrefix).open")
        select(secondaryDelay, moving: down + up)
        adjust(element("\(secondaryPrefix).later"), prefix: secondaryPrefix)
        XCTAssertTrue(element("\(secondaryPrefix).value").wait(for: \.label, toEqual: "+100 ms", timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(secondaryDelay.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(primary.waitForExistence(timeout: 8), app.debugDescription)

        select(delay, moving: up + down)
        XCTAssertTrue(ruler.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(value.label, "0 ms", "The separate secondary adjustment must not have changed the primary offset.")
        let cue = try XCTUnwrap((ruler.value as? String).flatMap { Int($0.replacingOccurrences(of: "Original cue ", with: "")) })
        let sourceSeconds = Double(originalTicks) / 10_000_000
        XCTAssertEqual(8.017 + Double(cue) / 10, sourceSeconds, accuracy: 0.15,
                       "The original-source cue index must follow the actual Jellyfin position after the eight-second EDL cut.")
        adjust(later)
        XCTAssertEqual(value.label, "+100 ms")
        assertCue(cue - 1)
        adjust(reset)
        XCTAssertEqual(value.label, "0 ms")
        assertCue(cue)
        adjust(earlier)
        XCTAssertEqual(value.label, "-100 ms")
        assertCue(cue + 1)
        adjust(reset)
        XCTAssertEqual(value.label, "0 ms")
        assertCue(cue)
        remote.press(.menu)
        XCTAssertTrue(delay.waitForExistence(timeout: 8), "One Back from timing must return to the native External Subtitles tab.")
        XCTAssertFalse(value.exists)

        select(secondarySettings, moving: down + up)
        XCTAssertTrue(secondaryDelay.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(secondaryDelay.label.contains("+100 ms") || secondaryDelay.value as? String == "+100 ms",
                      "Adjusting and resetting the primary delay must preserve the selected secondary delay.")
        remote.press(.menu)
        XCTAssertTrue(primary.waitForExistence(timeout: 8), app.debugDescription)

        select(off, moving: down + up)
        XCTAssertEqual(primary.value as? String, "Off")
        XCTAssertFalse(delay.exists, "The primary delay should disappear when switching captions Off.")
        XCTAssertEqual(app.staticTexts["playback.secondarySubtitleText"].label, "Independent secondary cue")
    }

    @MainActor
    private func openNativeTVContentTab(_ title: String, showing detail: XCUIElement, in app: XCUIApplication,
                                        remote: XCUIRemote, restoredRow: XCUIElement? = nil) {
        func showingDetails() -> Bool { detail.exists || restoredRow?.exists == true }
        let tabs = app.collectionViews["AVInfoMenuCollection"].cells
        let speed = app.cells["Playback Speed"].firstMatch
        if !speed.exists { remote.press(.up) }
        XCTAssertTrue(speed.waitForExistence(timeout: 8), app.debugDescription)
        func focused(_ element: XCUIElement) -> Bool {
            element.hasFocus || element.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        for direction in [XCUIRemote.Button.down, .down, .up, .down, .up]
            where !showingDetails() && !tabs.allElementsBoundByIndex.contains(where: focused) {
            remote.press(direction)
        }
        let target = tabs.containing(.staticText, identifier: title).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !showingDetails() && !focused(target) {
            guard let active = tabs.allElementsBoundByIndex.first(where: focused) else { break }
            remote.press(active.frame.midX < target.frame.midX ? .right : .left)
        }
        if !showingDetails() && focused(target) { remote.press(.select) }
        XCTAssertTrue(showingDetails() || detail.waitForExistence(timeout: 8), app.debugDescription)
    }

    // The pinned Apple TV player offers Info only when its saved button choice allows it.
    @MainActor
    func testStockJellyfinPlayerButtonsControlOnlyNativeInformation() async throws {
        try await verifyStockPlaybackInformation(playerButtons: true)
    }

    // The pinned tvOS OSD opens the selected source's stream information over the same player.
    @MainActor
    func testStockJellyfinPlaybackInformationKeepsThePausedSource() async throws {
        try await verifyStockPlaybackInformation(playerButtons: false)
    }

    @MainActor
    private func verifyStockPlaybackInformation(playerButtons: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_BROWSE_SEARCH_URL"],
              let address = URL(string: value), address.host == "127.0.0.1",
              let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let item = environment["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = environment["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let mode = environment["MOONFIN_TV_PLAYBACK_INFO_MODE"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV playback diagnostics fixture.")
        }
        let scenario = environment["MOONFIN_TV_STANDALONE_STEPS"]
        guard !playerButtons || ["info-hidden", "info-restored", "info-configured-hidden", "info-restored-baseline"].contains(scenario) else {
            throw XCTSkip("Run the stock Apple TV Playback Information visibility fixture.")
        }
        let hidesInformation = scenario == "info-hidden" || scenario == "info-configured-hidden"
        continueAfterFailure = false
        struct Receipt: Decodable { let events: [Event] }
        func events() async throws -> [Event] {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func waitForEvent(after count: Int = 0, _ predicate: (Event) -> Bool) async throws -> Event {
            let deadline = ContinuousClock.now + .seconds(24)
            var last = try await events()
            while !last.dropFirst(count).contains(where: predicate), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                last = try await events()
            }
            return try XCTUnwrap(last.dropFirst(count).last(where: predicate), "\(last)")
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        func focused(_ element: XCUIElement) -> Bool {
            element.exists && (element.hasFocus || element.otherElements.firstMatch.exists && element.otherElements.firstMatch.hasFocus)
        }
        func move(to element: XCUIElement, with directions: [XCUIRemote.Button]) {
            for direction in directions where !focused(element) { remote.press(direction) }
        }
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        app.launchArguments = ["-resumePlayback", "YES", "-applyEDL", "YES"]
        if scenario == "info-configured-hidden" {
            app.launchArguments += ["-hiddenOsdButtonsTv", "favorite,info,zoom"]
        }
        app.launch()
        defer { app.terminate() }
        if playerButtons, scenario == "info-hidden" || scenario == "info-restored" {
            func openPlayerButtons() {
                openStockPlaybackSetting(in: app, remote: remote, query: "Player Buttons", resultID: "player-buttons")
            }
            let setting = element("settings.playback.playerButtons.info")
            func assertInfoToggle(_ value: String) {
                XCTAssertTrue(setting.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertEqual(setting.value as? String, value, "The native Playback Information switch must show its saved value.")
            }
            openPlayerButtons()
            assertInfoToggle("1")
            selectCaptionPaneControl(setting, in: app, remote: remote, moving: [.down, .down, .up, .down])
            assertInfoToggle("0")
            app.terminate()
            app.launch()
            openPlayerButtons()
            assertInfoToggle("0")
            if scenario == "info-restored" {
                selectCaptionPaneControl(setting, in: app, remote: remote, moving: [.down, .down, .up, .down])
                assertInfoToggle("1")
            }
            app.terminate()
            app.launch()
        }
        let featured = element("catalog.featured")
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        let card = featured.label.contains("Playback Diagnostics Fixture") && !featured.label.contains("Unplayed")
            ? featured : element("catalog.item.\(item)")
        move(to: card, with: Array(repeating: .down, count: 7))
        XCTAssertTrue(focused(card), app.debugDescription)
        remote.press(.select)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        if let cut = environment["MOONFIN_TV_PLAYBACK_INFO_CUT"], !cut.isEmpty {
            let version = app.buttons["detail.version"].firstMatch
            XCTAssertTrue(version.waitForExistence(timeout: 8), app.debugDescription)
            move(to: version, with: Array(repeating: .down, count: 7))
            XCTAssertTrue(focused(version), app.debugDescription)
            remote.press(.select)
            let selectedCut = app.buttons[cut].firstMatch
            XCTAssertTrue(selectedCut.waitForExistence(timeout: 8), app.debugDescription)
            move(to: selectedCut, with: Array(repeating: .down, count: 6))
            XCTAssertTrue(focused(selectedCut), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(selectedCut.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(version.value as? String, cut)
            move(to: play, with: [.up, .left, .left, .up, .left])
        } else {
            move(to: play, with: [.down, .left, .left, .down])
        }
        XCTAssertTrue(focused(play), app.debugDescription)
        remote.press(.select)

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)
        let start = try await waitForEvent { $0.event == "start" }
        let sessionID = try XCTUnwrap(start.session)
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.source, source)
        XCTAssertEqual(start.status, 204)
        XCTAssertEqual(start.method, mode == "direct" ? "DirectPlay" : "Transcode")
        XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, 4, accuracy: 0.7)

        remote.press(.playPause)
        let pause = try await waitForEvent { $0.event == "progress" && $0.session == sessionID && $0.paused == true }
        let pauseTicks = try XCTUnwrap(pause.ticks)
        XCTAssertGreaterThanOrEqual(pauseTicks, 40_000_000)
        let before = try await events()
        XCTAssertTrue(before.contains { $0.event == "edl" && $0.item == item && $0.source == source && $0.status == 200 })

        let nativeOptions = app.cells["Playback Options"].firstMatch
        let speed = app.cells["Playback Speed"].firstMatch
        let nativeInfo = app.cells["Playback Info"].firstMatch
        let overlayInfo = app.buttons["playback.information.open"].firstMatch
        if !speed.exists { remote.press(.up) }
        XCTAssertTrue(speed.waitForExistence(timeout: 6), app.debugDescription)
        let transport = [nativeOptions, nativeInfo, app.cells["Playback Timeline"].firstMatch, speed,
                         app.cells["AVAudibleSettings"].firstMatch, app.cells["AVLegibleSettings"].firstMatch]
        func focusTransport(_ target: XCUIElement) {
            guard target.exists else { return }
            if !transport.contains(where: focused) { remote.press(.up) }
            if !transport.contains(where: focused) { remote.press(.down) }
            for _ in 0..<6 where !focused(target) {
                guard let current = transport.first(where: focused) else { break }
                remote.press(current.frame.midX < target.frame.midX ? .right : .left)
            }
        }

        func exerciseTransport(after count: Int) async throws -> Event {
            remote.press(.playPause)
            let resumed = try await waitForEvent(after: count) {
                $0.event == "progress" && $0.session == sessionID && $0.source == source && $0.paused == false
            }
            let elapsed = try XCTUnwrap(resumed.ticks)
            _ = try await waitForEvent(after: count) {
                $0.event == "progress" && $0.session == sessionID && $0.source == source
                    && $0.paused == false && ($0.ticks ?? 0) > elapsed + 5_000_000
            }
            let playing = try await events()
            remote.press(.playPause)
            return try await waitForEvent(after: playing.count) {
                $0.event == "progress" && $0.session == sessionID && $0.source == source && $0.paused == true
            }
        }

        func closeOriginalPlayer(at finalTicks: Int64) async throws {
            let screen = element("playback-screen")
            for _ in 0..<3 where screen.exists { remote.press(.menu) }
            XCTAssertTrue(screen.waitForNonExistence(timeout: 8), app.debugDescription)
            let stop = try await waitForEvent { $0.event == "stop" }
            XCTAssertTrue(stop.authorized)
            XCTAssertEqual(stop.session, sessionID)
            XCTAssertEqual(stop.item, item)
            XCTAssertEqual(stop.source, source)
            XCTAssertEqual(stop.status, 204)
            XCTAssertEqual(Double(try XCTUnwrap(stop.ticks)) / 10_000_000, Double(finalTicks) / 10_000_000, accuracy: 0.25)
            let final = try await events()
            XCTAssertEqual(final.filter { $0.event == "negotiate" }.count, 1)
            XCTAssertEqual(final.filter { $0.event == "start" }.count, 1)
            XCTAssertEqual(final.filter { $0.event == "stop" }.count, 1)
            XCTAssertTrue(final.contains { $0.event == (mode == "direct" ? "stream" : "hls") })
        }

        func openNativeOptions(containing item: XCUIElement) {
            focusTransport(nativeOptions)
            XCTAssertTrue(focused(nativeOptions), app.debugDescription)
            remote.press(.select)
            if !item.waitForExistence(timeout: 2) {
                remote.press(.menu)
                XCTAssertTrue(close.exists, app.debugDescription)
                focusTransport(nativeOptions)
                XCTAssertTrue(focused(nativeOptions), app.debugDescription)
                remote.press(.select)
            }
        }

        if hidesInformation {
            XCTAssertFalse(overlayInfo.exists, "Hidden native Info must not appear on the SwiftUI player overlay.")
            XCTAssertTrue(speed.exists, "The other optional Speed control should remain available.")
            let next = app.cells.containing(.staticText, identifier: "Next").firstMatch
            openNativeOptions(containing: next)
            XCTAssertTrue(next.waitForExistence(timeout: 8), app.debugDescription)
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Native Playback Options with saved \(scenario ?? "")"
            attachment.lifetime = .keepAlways
            add(attachment)
            let submenuInfo = app.cells.containing(.staticText, identifier: "Playback Info").firstMatch
            XCTAssertFalse(nativeInfo.exists || submenuInfo.exists,
                           "The saved hidden Info choice must remove the native action.")
            XCTAssertFalse(overlayInfo.exists)
            if mode == "direct" {
                let pending = try await events()
                move(to: next, with: [.up, .down, .down, .down, .down, .down])
                XCTAssertTrue(focused(next), app.debugDescription)
                remote.press(.select)
                _ = try await waitForEvent(after: pending.count) {
                    $0.event == "progress" && $0.session == sessionID && $0.source == source
                        && $0.paused == true && $0.ticks == 240_000_000
                }
            } else {
                remote.press(.menu)
            }
            let chapter = try await events()
            let held = try await exerciseTransport(after: chapter.count)
            try await closeOriginalPlayer(at: XCTUnwrap(held.ticks))
            return
        }
        XCTAssertFalse(overlayInfo.exists, "Restored Info should appear only in the native content rail.")
        let method = element("playback.information.method")
        openNativeTVContentTab("Playback Info", showing: method, in: app, remote: remote)
        XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
        let encodingWasRequested = before.contains { $0.event == "hls" && $0.videoStreamCopy?.lowercased() == "false" }
        let expectedMethod = mode == "direct" ? "Direct Play" : encodingWasRequested ? "Transcoding Requested" : "Server Stream"
        XCTAssertEqual(method.value as? String, expectedMethod)
        let sourceContainer = try XCTUnwrap(element("playback.information.container").value as? String)
        // Jellyfin's PlaybackInfo can name the MP4 fixture by its QuickTime-compatible container family.
        XCTAssertTrue((mode == "direct" ? ["MP4", "MOV"] : ["MKV", "MATROSKA"]).contains(sourceContainer))
        let sourceCodec = element("playback.information.videoCodec")
        for _ in 0..<10 where !sourceCodec.exists { remote.press(.down) }
        XCTAssertTrue(sourceCodec.exists, app.debugDescription)
        XCTAssertEqual(sourceCodec.value as? String, mode == "encode" ? "MPEG4" : "H.264")
        XCTAssertEqual(element("playback.information.videoResolution").value as? String, "640 × 360")
        let sourceAudio = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "AAC")).firstMatch
        for _ in 0..<10 where !sourceAudio.exists { remote.press(.down) }
        XCTAssertTrue(sourceAudio.exists, app.debugDescription)
        if mode == "encode" {
            let offeredCodec = element("playback.information.outputVideoCodec")
            for _ in 0..<10 where !offeredCodec.exists { remote.press(.down) }
            XCTAssertTrue(offeredCodec.exists, app.debugDescription)
            XCTAssertTrue((offeredCodec.value as? String)?.contains("H.264") == true)
        }
        if encodingWasRequested {
            let process = element("playback.information.requestedVideoProcessing")
            for _ in 0..<10 where !process.exists { remote.press(.down) }
            XCTAssertTrue(process.exists, app.debugDescription)
            XCTAssertEqual(process.value as? String, "Encoding requested")
        }
        if playerButtons {
            let stage = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            stage.name = "Restored native Playback Information for stock \(mode)"
            stage.lifetime = .keepAlways
            add(stage)
            if mode == "remux" {
                let request = try XCTUnwrap(before.first {
                    $0.event == "hls" && $0.session == sessionID && $0.source == source
                        && $0.authorized && $0.offeredVideoCodec != nil
                })
                let offered = try XCTUnwrap(request.offeredVideoCodec?.lowercased())
                let process = element("playback.information.requestedVideoProcessing")
                if offered == "copy", request.videoStreamCopy?.lowercased() != "false" {
                    for _ in 0..<10 where !process.exists { remote.press(.down) }
                    XCTAssertTrue(process.exists, app.debugDescription)
                    XCTAssertEqual(process.value as? String, "Stream copy requested")
                    XCTAssertFalse(element("playback.information.outputVideoCodec").exists)
                } else {
                    let offeredCodec = element("playback.information.outputVideoCodec")
                    for _ in 0..<10 where !offeredCodec.exists { remote.press(.down) }
                    XCTAssertTrue(offeredCodec.exists, app.debugDescription)
                    XCTAssertEqual(offeredCodec.label, "Offered Video Codecs")
                    XCTAssertTrue(offered.split(separator: ",").contains("h264"))
                    XCTAssertTrue((offeredCodec.value as? String)?.contains("H.264") == true)
                    XCTAssertFalse(process.exists, "A permissive offer does not say how the server actually processed the video.")
                }
            } else {
                XCTAssertFalse(element("playback.information.requestedVideoProcessing").exists)
            }
        }
        // HLS offers do not identify a single observed rendition. Direct playback reports the source tracks.
        XCTAssertFalse(element("playback.information.observedVideoCodec").exists)

        remote.press(.menu)
        XCTAssertTrue(method.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(close.exists, "One Back from Playback Info must return to the same player.")
        let returned = try await events()
        let stableEvents = ["negotiate", "edl", "start", "stop"]
        XCTAssertEqual(returned.filter { stableEvents.contains($0.event) }.count,
                       before.filter { stableEvents.contains($0.event) }.count)
        for report in returned.dropFirst(before.count) where report.event == "progress" {
            XCTAssertEqual(report.session, sessionID)
            XCTAssertEqual(report.source, source)
            XCTAssertEqual(report.paused, true)
            XCTAssertEqual(Double(try XCTUnwrap(report.ticks)) / 10_000_000, Double(pauseTicks) / 10_000_000, accuracy: 0.25)
        }
        if playerButtons {
            let held = try await exerciseTransport(after: returned.count)
            try await closeOriginalPlayer(at: XCTUnwrap(held.ticks))
            return
        }
        remote.press(.menu)
        if close.exists && speed.exists { remote.press(.menu) }
        if close.exists { remote.press(.menu) }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        let stop = try await waitForEvent { $0.event == "stop" }
        XCTAssertEqual(stop.session, sessionID)
        XCTAssertEqual(stop.source, source)
        XCTAssertEqual(stop.status, 204)
        XCTAssertEqual(Double(try XCTUnwrap(stop.ticks)) / 10_000_000, Double(pauseTicks) / 10_000_000, accuracy: 0.25)
        let final = try await events()
        XCTAssertEqual(final.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(final.filter { $0.event == "stop" }.count, 1)
        func normalizedID(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(final.allSatisfy {
            normalizedID($0.item) == normalizedID(item)
                && ($0.source == nil || $0.source.map(normalizedID) == normalizedID(source)) && $0.authorized
        }, "\(final)")
        XCTAssertTrue(final.contains { $0.event == (mode == "direct" ? "stream" : "hls") })
    }
}
#endif
