import Foundation
import XCTest

#if os(iOS) || os(tvOS)
final class MoonbaseIncompleteRecordingsUITests: XCTestCase {
    private struct DVRFinishReceipt: Decodable {
        struct Neighbor: Decodable, Equatable {
            let id: String
            let program: String
            let status: String
        }

        struct Snapshot: Decodable {
            let id: String
            let title: String
            let timer: String?
            let type: String
            let recordingStatus: String?
            let fileSource: String
            let fileBytes: Int64
            let runtime: Int64?
            let episodeTitle: String?
            let series: String?
            let season: Int?
            let episode: Int?
            let bookmark: Int64?
            let viewerFavorite: Bool
            let peerFavorite: Bool?
            let peerBookmark: Int64?
            let neighbor: Neighbor?
        }

        struct Event: Decodable {
            let phase: String
            let item: String?
            let source: String?
            let viewer: String?
            let session: String?
            let timer: String?
            let type: String?
            let status: Int?
            let authorized: Bool?
            let ticks: Int64?
            let canSeek: Bool?
        }

        struct Source: Decodable {
            let id: String?
            let infinite: Bool?
            let tuner: String?
        }

        let version: String
        let recording: String
        let viewer: String
        let initial: Snapshot
        let current: Snapshot
        let initialTunerOpens: Int
        let tunerOpens: Int
        let viewerPlayed: Bool
        let peerPlayed: Bool
        let recordingWrites: Int
        let events: [Event]
        let sources: [Source]
    }

    #if os(iOS)
    @MainActor
    func testStockJellyfinWatchesTheExactRecordingWhileTheTunerKeepsWriting() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_ACTIVE_DVR_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let password = environment["MOONFIN_ACTIVE_DVR_PASSWORD"],
              let viewerID = environment["MOONFIN_ACTIVE_DVR_USER_ID"],
              let itemID = environment["MOONFIN_ACTIVE_DVR_ITEM"],
              let timerID = environment["MOONFIN_ACTIVE_DVR_TIMER"],
              let sourceID = environment["MOONFIN_ACTIVE_DVR_SOURCE"],
              let authorization = environment["MOONFIN_ACTIVE_DVR_AUTHORIZATION"] else {
            throw XCTSkip("Run the disposable Jellyfin active recording integration.")
        }
        continueAfterFailure = false
        let app = openStockRecordingDetails(address: address, password: password, title: "Growing DVR Fixture")
        defer { app.terminate() }
        XCTAssertFalse(app.buttons["dvr.recording.watched"].exists,
                       "A growing recording should retain its own playback and timer flow.")
        XCTAssertFalse(app.staticTexts["dvr.recording.episodeContext"].exists)
        let play = app.buttons["dvr.recording.play"]
        tap(play)

        let first = try await dvrPlaybackPosition(at: url, authorization: authorization, itemID: itemID,
                                                 sourceID: sourceID, viewerID: viewerID, after: 0)
        let next = try await dvrPlaybackPosition(at: url, authorization: authorization, itemID: itemID,
                                                sourceID: sourceID, viewerID: viewerID, after: first + 10_000_000)
        XCTAssertGreaterThan(next, first)
        XCTAssertTrue(try hasRecordingPixels(), "The signed player must display the genuine tuner picture.")
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Stock Jellyfin plays the growing recording"
        image.lifetime = .keepAlways
        add(image)

        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        let timerURL = url.appending(path: "LiveTv/Timers").appending(component: timerID)
            .appending(queryItems: [URLQueryItem(name: "UserId", value: viewerID)])
        let timer = try await dvrObject(at: timerURL, authorization: authorization)
        XCTAssertEqual(timer["Id"] as? String, timerID)
        XCTAssertEqual(timer["Status"] as? String, "InProgress")
    }

    private struct WatchedDVRReceipt: Decodable {
        struct EpisodeIdentity: Decodable {
            let series: String
            let season: Int
            let episode: Int
        }

        struct Event: Decodable {
            let phase: String
            let item: String?
            let source: String?
            let session: String?
            let viewer: String?
            let verb: String?
            let status: Int?
            let authorized: Bool?
            let played: Bool?
            let ticks: Int64?
            let sources: [String]?
        }

        let version: String
        let recording: String
        let title: String
        let fileSource: String
        let bytes: Int64
        let runtime: Int64
        let episodeIdentity: EpisodeIdentity?
        let initialTunerOpens: Int
        let tunerOpens: Int
        let viewerPlayed: Bool
        let peerPlayed: Bool
        let recordingWrites: Int
        let events: [Event]

        var playedWrites: [Event] { events.filter { $0.phase == "playedWrite" } }
    }

    @MainActor
    func testStockJellyfinReturnsFromGrowingPlaybackToTheSameCompletedEpisode() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_DVR_FINISH_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let password = environment["MOONFIN_DVR_FINISH_PASSWORD"],
              let key = environment["MOONFIN_DVR_FINISH_KEY"] else {
            throw XCTSkip("Run the disposable Jellyfin natural DVR completion fixture.")
        }
        continueAfterFailure = false

        func state() async throws -> DVRFinishReceipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(DVRFinishReceipt.self, from: data)
        }

        func wait(_ explanation: String, seconds: Int = 25,
                  until matches: (DVRFinishReceipt) -> Bool) async throws -> DVRFinishReceipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var receipt = try await state()
            while !matches(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(750))
                receipt = try await state()
            }
            XCTAssertTrue(matches(receipt), explanation)
            return receipt
        }

        let stock = try await state()
        let item = stock.recording
        let initial = stock.initial
        XCTAssertTrue(stock.version.hasPrefix("12.4"))
        XCTAssertEqual(initial.id, item)
        XCTAssertEqual(initial.type, "Recording")
        XCTAssertEqual(initial.recordingStatus, "InProgress")
        XCTAssertEqual(initial.fileSource, item)
        XCTAssertFalse(stock.peerPlayed)
        XCTAssertFalse(stock.viewerPlayed)
        XCTAssertFalse(initial.viewerFavorite)
        let timer = try XCTUnwrap(initial.timer)

        let app = openStockRecordingDetails(address: address, password: password, title: initial.title)
        defer { app.terminate() }
        let growingDetails = app.navigationBars[initial.title]
        let episodeContext = app.staticTexts["dvr.recording.episodeContext"].firstMatch
        let watched = app.buttons["dvr.recording.watched"].firstMatch
        let primary = app.buttons["dvr.recording.play"].firstMatch
        XCTAssertTrue(growingDetails.exists, app.debugDescription)
        XCTAssertFalse(episodeContext.exists)
        XCTAssertFalse(watched.exists)
        XCTAssertEqual(primary.label, "Play")
        tap(primary)

        let active = try await wait("The exact viewer must play the real growing recording before its timer finishes.") {
            $0.current.recordingStatus == "InProgress" && $0.events.contains {
                $0.phase == "progress" && $0.item == item && $0.source != nil && $0.source != item
                    && $0.authorized == true && ($0.ticks ?? 0) > 0
            }
        }
        let first = try XCTUnwrap(active.events.first { $0.phase == "start" })
        let growingSession = try XCTUnwrap(first.session)
        let growingSource = try XCTUnwrap(first.source)
        XCTAssertEqual(first.item, item)
        XCTAssertEqual(first.status, 204)
        XCTAssertNotEqual(growingSource, item)
        XCTAssertTrue(active.sources.contains { $0.id == growingSource && $0.infinite == true && $0.tuner == nil })
        XCTAssertTrue(active.events.contains { $0.phase == "timer" && $0.timer == timer && $0.viewer == stock.viewer
            && $0.authorized == true && $0.status == 200 })
        XCTAssertTrue(try hasRecordingPixels(), "The original growing player must show the real tuner recording.")

        let completed = try await wait("Stock must naturally complete this same authored recording.", seconds: 120) {
            $0.current.type == "Episode" && $0.current.timer == nil && ($0.current.runtime ?? 0) > 0
        }
        XCTAssertEqual(completed.current.id, item)
        XCTAssertEqual(completed.current.fileSource, item)
        XCTAssertEqual(completed.current.title, initial.episodeTitle)
        XCTAssertEqual(completed.current.series, initial.title)
        XCTAssertEqual(completed.current.season, 3)
        XCTAssertEqual(completed.current.episode, 7)
        XCTAssertGreaterThan(completed.current.fileBytes, initial.fileBytes)
        XCTAssertTrue(completed.peerPlayed)
        XCTAssertTrue(completed.events.allSatisfy { $0.phase != "stop" }, "The viewer must still be in the original player.")
        tap(app.revealPlayerCloseControl())

        let returned = try await wait("Closing the growing player must reread the same now-completed Details after its exact accepted Stop.", seconds: 12) {
            guard let stop = $0.events.firstIndex(where: {
                $0.phase == "stop" && $0.session == growingSession && $0.item == item && $0.source == growingSource
                    && $0.authorized == true && $0.status == 204
            }) else { return false }
            return $0.events.dropFirst(stop + 1).contains { $0.phase == "detailState" && $0.type == "Episode"
                && $0.item == item && $0.viewer == stock.viewer && $0.authorized == true && $0.status == 200 }
        }

        let details = app.navigationBars[completed.current.title]
        XCTAssertTrue(details.waitForExistence(timeout: 6), "Details must use the completed recording's own episode title.")
        XCTAssertEqual(episodeContext.label, "\(initial.title) • S3 E7")
        XCTAssertTrue(episodeContext.isHittable, app.debugDescription)
        XCTAssertTrue(app.staticTexts["Duration"].exists, "The exact completed runtime must replace the growing snapshot.")
        XCTAssertEqual(watched.label, returned.viewerPlayed ? "Mark Unwatched" : "Mark Watched")
        XCTAssertEqual(app.buttons["dvr.recording.favorite"].firstMatch.label, "Add to Favorites")
        let photo = XCTAttachment(screenshot: app.screenshot())
        photo.name = "Same Details after stock DVR completion"
        photo.lifetime = .keepAlways
        add(photo)

        let bookmark = returned.current.bookmark ?? 0
        let canResume = bookmark > 0 && bookmark < (returned.current.runtime ?? 0)
        XCTAssertEqual(primary.label, canResume ? "Resume" : "Play")
        let restart = app.buttons["dvr.recording.restart"].firstMatch
        XCTAssertEqual(restart.exists, canResume)
        tap(canResume ? restart : primary)
        let replayed = try await wait("The next deliberate playback must use the finite exact recording file without opening a tuner.") {
            $0.events.contains { $0.phase == "start" && $0.item == item && $0.session != growingSession
                && $0.source == item && $0.canSeek == true && $0.status == 204 && $0.authorized == true }
            && $0.events.contains { $0.phase == "progress" && $0.item == item && $0.source == item
                && $0.session != growingSession && ($0.ticks ?? 0) > 0 && $0.authorized == true }
        }
        let second = try XCTUnwrap(replayed.events.last { $0.phase == "start" })
        let finiteSession = try XCTUnwrap(second.session)
        XCTAssertEqual(second.ticks, 0)
        XCTAssertTrue(replayed.sources.contains { $0.id == item && $0.infinite != true && $0.tuner == nil })
        XCTAssertTrue(try hasRecordingPixels(), "The second player must show the finite recording.")
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let finished = try await wait("Close must retire the finite file's exact playback session.") {
            $0.events.contains { $0.phase == "stop" && $0.item == item && $0.source == item
                && $0.session == finiteSession && $0.status == 204 && $0.authorized == true }
        }
        XCTAssertEqual(finished.events.filter { $0.phase == "start" }.map(\.session), [growingSession, finiteSession])
        XCTAssertEqual(finished.events.filter { $0.phase == "stop" }.map(\.session), [growingSession, finiteSession])
        XCTAssertEqual(finished.events.filter { $0.phase == "timer" }.map(\.timer), [timer])
        XCTAssertTrue(finished.events.allSatisfy { $0.phase != "playedWrite" && $0.phase != "close" })
        XCTAssertEqual(finished.recordingWrites, 0)
        XCTAssertEqual(finished.initialTunerOpens, 1)
        XCTAssertEqual(finished.tunerOpens, 1)
        XCTAssertTrue(finished.peerPlayed)
        XCTAssertFalse(finished.current.viewerFavorite)
        tap(details.buttons.firstMatch)
        XCTAssertTrue(app.navigationBars["Recordings"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons[initial.title].firstMatch.isHittable || app.buttons[completed.current.title].firstMatch.isHittable)
    }

    @MainActor
    func testStockJellyfinCompletedRecordingTogglesOnlyTheExactViewersWatchedState() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_DVR_WATCHED_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let password = environment["MOONFIN_DVR_WATCHED_PASSWORD"],
              let key = environment["MOONFIN_DVR_WATCHED_KEY"],
              let mode = environment["MOONFIN_DVR_WATCHED_MODE"] else {
            throw XCTSkip("Run the disposable stock Jellyfin completed recording Watched fixture.")
        }
        continueAfterFailure = false

        func fixture(path: String = "state", method: String = "GET", status: Int = 200) async throws -> Data {
            var request = URLRequest(url: url.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status)
            return data
        }
        func read() async throws -> WatchedDVRReceipt {
            try await JSONDecoder().decode(WatchedDVRReceipt.self, from: fixture())
        }
        func wait(_ explanation: String,
                  until matches: (WatchedDVRReceipt) -> Bool) async throws -> WatchedDVRReceipt {
            let deadline = ContinuousClock.now + .seconds(22)
            var result = try await read()
            while !matches(result), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                result = try await read()
            }
            XCTAssertTrue(matches(result), explanation)
            return result
        }

        let stock = try await read()
        XCTAssertTrue(stock.version.hasPrefix("12.4"))
        XCTAssertEqual(stock.fileSource, stock.recording)
        XCTAssertGreaterThan(stock.bytes, 100_000)
        XCTAssertGreaterThan(stock.runtime, 120_000_000)
        XCTAssertGreaterThan(stock.initialTunerOpens, 0)
        XCTAssertFalse(stock.viewerPlayed)
        XCTAssertTrue(stock.peerPlayed)

        let app = openStockRecordingDetails(address: address, password: password, title: stock.title)
        defer { app.terminate() }
        let details = app.navigationBars[stock.title]
        let recordings = app.navigationBars["Recordings"]
        let row = app.buttons[stock.title].firstMatch
        let play = app.buttons["dvr.recording.play"].firstMatch
        let watched = app.buttons["dvr.recording.watched"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(play.isHittable, app.debugDescription)
        XCTAssertNil(stock.episodeIdentity)
        XCTAssertFalse(app.staticTexts["dvr.recording.episodeContext"].exists)
        let opened = try await wait("Details must read the exact authorized completed recording.") {
            $0.events.contains { $0.phase == "recording" && $0.item == stock.recording && $0.authorized == true && $0.status == 200 }
        }
        XCTAssertTrue(opened.playedWrites.isEmpty)
        XCTAssertFalse(opened.events.contains { $0.phase == "negotiate" || $0.phase == "start" })
        XCTAssertTrue(watched.waitForExistence(timeout: 5), "Completed recording Details needs the ordinary Watched action.")
        XCTAssertTrue(watched.isHittable, app.debugDescription)
        XCTAssertEqual(watched.label, "Mark Watched")

        if mode == "revoked" {
            _ = try await fixture(path: "revoke-detail", method: "POST", status: 204)
            tap(watched)
            let alert = app.alerts["Recordings"]
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            tap(alert.buttons["OK"])
            let refused = try await wait("The action must recheck the exact recording before writing.") {
                $0.events.dropFirst(opened.events.count).contains {
                    $0.phase == "recording" && $0.item == stock.recording && $0.authorized == true && $0.status == 403
                }
            }
            XCTAssertTrue(refused.playedWrites.isEmpty)
            XCTAssertFalse(refused.viewerPlayed)
            XCTAssertTrue(refused.peerPlayed)
            XCTAssertEqual(refused.recordingWrites, 0)
            XCTAssertEqual(refused.tunerOpens, stock.initialTunerOpens)
            XCTAssertEqual(watched.label, "Mark Watched")
            tap(details.buttons.firstMatch)
            XCTAssertTrue(recordings.waitForExistence(timeout: 8))
            XCTAssertTrue(row.isHittable)
            return
        }

        tap(watched)
        let marked = try await wait("Stock must store Watched for the exact recording while preserving the other viewer.") {
            $0.viewerPlayed && $0.peerPlayed && $0.playedWrites.count == 1
                && $0.playedWrites.first?.played == true
        }
        XCTAssertEqual(marked.playedWrites.map(\.verb), ["POST"])
        XCTAssertEqual(marked.playedWrites.map(\.item), [stock.recording])
        XCTAssertTrue(marked.playedWrites.allSatisfy { $0.authorized == true && $0.status == 200 })
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                       "dvr.recording.watched", "Mark Unwatched"))
            .firstMatch.waitForExistence(timeout: 8))
        let markedState = XCTAttachment(screenshot: app.screenshot())
        markedState.name = "Completed DVR Details after stock confirmed Watched"
        markedState.lifetime = .keepAlways
        add(markedState)
        tap(details.buttons.firstMatch)
        XCTAssertTrue(recordings.waitForExistence(timeout: 8))
        tap(row)
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        XCTAssertEqual(watched.label, "Mark Unwatched")
        let reopened = try await read()
        XCTAssertEqual(reopened.playedWrites.count, 1)

        tap(watched)
        let cleared = try await wait("Stock must clear the exact viewer's Watched state and preserve the peer has watched it.") {
            !$0.viewerPlayed && $0.peerPlayed && $0.playedWrites.count == 2
                && $0.playedWrites.last?.played == false
        }
        XCTAssertEqual(cleared.playedWrites.map(\.verb), ["POST", "DELETE"])
        XCTAssertEqual(cleared.playedWrites.map(\.item), [stock.recording, stock.recording])
        XCTAssertTrue(cleared.playedWrites.allSatisfy { $0.authorized == true && $0.status == 200 })
        XCTAssertFalse(cleared.events.contains { $0.phase == "negotiate" || $0.phase == "start" })
        XCTAssertEqual(cleared.tunerOpens, stock.initialTunerOpens)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                       "dvr.recording.watched", "Mark Watched"))
            .firstMatch.waitForExistence(timeout: 8))

        tap(play)
        let started = try await wait("The exact recorded archive must play after explicit Play.") {
            $0.events.contains { $0.phase == "start" && $0.item == stock.recording && $0.source == stock.fileSource
                && $0.authorized == true && $0.status == 204 }
                && $0.events.contains { $0.phase == "recordingMedia" && $0.item == stock.recording && $0.authorized == true }
        }
        let session = try XCTUnwrap(started.events.first { $0.phase == "start" }?.session)
        XCTAssertTrue(started.events.contains {
            $0.phase == "negotiate" && $0.session == session && $0.item == stock.recording && $0.authorized == true
                && $0.sources?.contains(stock.fileSource) == true
        })
        _ = try await wait("The completed source must report advancing playback in the same session.") {
            $0.events.contains { $0.phase == "progress" && $0.session == session && $0.source == stock.fileSource
                && ($0.ticks ?? 0) >= 10_000_000 && $0.authorized == true }
        }
        XCTAssertTrue(try hasRecordingPixels(), "The signed player must display the real tuner recording.")
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = "Exact completed DVR recording plays after the Watched changes"
        picture.lifetime = .keepAlways
        add(picture)
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let stopped = try await wait("Native Close must stop the exact completed recording once.") {
            $0.events.contains {
                $0.phase == "stop" && $0.session == session && $0.source == stock.fileSource && $0.item == stock.recording
                    && $0.status == 204 && $0.authorized == true
            }
        }
        XCTAssertEqual(stopped.events.filter { $0.phase == "start" }.map(\.session), [session])
        XCTAssertEqual(stopped.events.filter { $0.phase == "stop" }.map(\.session), [session])
        XCTAssertTrue(stopped.viewerPlayed, "Stock Jellyfin marks this short completed recording played after playback.")
        let refreshedWatched = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                               "dvr.recording.watched", "Mark Unwatched")).firstMatch
        XCTAssertTrue(refreshedWatched.waitForExistence(timeout: 8),
                      "Returning from playback must refresh Watched on the same completed recording.")
        let returned = try await read()
        let stopIndex = try XCTUnwrap(returned.events.firstIndex { $0.phase == "stop" && $0.session == session })
        XCTAssertTrue(returned.events.dropFirst(stopIndex + 1).contains {
            $0.phase == "recording" && $0.item == stock.recording && $0.authorized == true && $0.status == 200
        })
        XCTAssertEqual(returned.playedWrites.count, 2)
        tap(details.buttons.firstMatch)
        XCTAssertTrue(recordings.waitForExistence(timeout: 8))
        XCTAssertTrue(row.isHittable)
        let finished = try await read()
        XCTAssertEqual(finished.playedWrites.count, 2)
        XCTAssertEqual(finished.recordingWrites, 0)
        XCTAssertEqual(finished.tunerOpens, stock.initialTunerOpens)
        XCTAssertTrue(finished.peerPlayed)
    }

    @MainActor
    func testStockJellyfinCompletedEpisodeShowsItsOwnSeriesAndNumber() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_DVR_WATCHED_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let password = environment["MOONFIN_DVR_WATCHED_PASSWORD"],
              let key = environment["MOONFIN_DVR_WATCHED_KEY"] else {
            throw XCTSkip("Run the completed stock Jellyfin recording episode metadata integration.")
        }
        continueAfterFailure = false

        func state() async throws -> WatchedDVRReceipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(WatchedDVRReceipt.self, from: data)
        }

        func wait(_ explanation: String, until matches: (WatchedDVRReceipt) -> Bool) async throws -> WatchedDVRReceipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !matches(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(matches(receipt), explanation)
            return receipt
        }

        let stock = try await state()
        XCTAssertTrue(stock.version.hasPrefix("12.4"))
        XCTAssertGreaterThan(stock.bytes, 100_000)
        XCTAssertEqual(stock.recording, stock.fileSource)
        XCTAssertFalse(stock.viewerPlayed)
        XCTAssertTrue(stock.peerPlayed)
        let identity = try XCTUnwrap(stock.episodeIdentity)
        XCTAssertNotEqual(stock.title, identity.series)
        XCTAssertEqual(identity.season, 3)
        XCTAssertEqual(identity.episode, 7)
        let label = "\(identity.series) • S\(identity.season) E\(identity.episode)"

        let app = openStockRecordingDetails(address: address, password: password, title: stock.title)
        defer { app.terminate() }
        let details = app.navigationBars[stock.title]
        let recordings = app.navigationBars["Recordings"]
        let row = app.buttons[stock.title].firstMatch
        let play = app.buttons["dvr.recording.play"].firstMatch
        let watched = app.buttons["dvr.recording.watched"].firstMatch
        let favorite = app.buttons["dvr.recording.favorite"].firstMatch
        let episode = app.staticTexts["dvr.recording.episodeContext"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let opened = try await wait("Details must read the exact recording as the ordinary viewer.") {
            $0.events.contains { $0.phase == "recording" && $0.item == stock.recording && $0.authorized == true && $0.status == 200 }
        }
        XCTAssertFalse(opened.events.contains { $0.phase == "negotiate" || $0.phase == "start" })
        XCTAssertTrue(opened.playedWrites.isEmpty)
        XCTAssertTrue(episode.waitForExistence(timeout: 5), "Details must display the completed recording's own series and episode number.")
        XCTAssertTrue(episode.isHittable, "The episode context must fit in the native Details screen.")
        XCTAssertEqual(episode.label, label)
        XCTAssertTrue(play.isHittable && favorite.isHittable && watched.isHittable, app.debugDescription)
        XCTAssertEqual(watched.label, "Mark Watched")
        let photo = XCTAttachment(screenshot: app.screenshot())
        photo.name = "Stock episode DVR Details with exact series and number"
        photo.lifetime = .keepAlways
        add(photo)

        tap(play)
        let playing = try await wait("The exact completed episode file must play and advance after explicit Play.") {
            $0.events.contains { $0.phase == "start" && $0.item == stock.recording && $0.source == stock.fileSource
                && $0.authorized == true && $0.status == 204 }
                && $0.events.contains { $0.phase == "recordingMedia" && $0.item == stock.recording && $0.authorized == true }
                && $0.events.contains { $0.phase == "progress" && $0.item == stock.recording && $0.source == stock.fileSource
                    && ($0.ticks ?? 0) > 0 && $0.authorized == true }
        }
        let session = try XCTUnwrap(playing.events.first { $0.phase == "start" }?.session)
        XCTAssertTrue(playing.events.contains {
            $0.phase == "negotiate" && $0.session == session && $0.item == stock.recording && $0.authorized == true
                && $0.sources?.contains(stock.fileSource) == true
        })
        XCTAssertTrue(try hasRecordingPixels(), "The signed player must show the real recorded episode.")
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = "Exact completed DVR episode playing"
        picture.lifetime = .keepAlways
        add(picture)

        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let returned = try await wait("Close must report the exact Stop and reread the same recording Details.") {
            guard let stop = $0.events.firstIndex(where: {
                $0.phase == "stop" && $0.session == session && $0.item == stock.recording && $0.source == stock.fileSource
                    && $0.status == 204 && $0.authorized == true
            }) else { return false }
            return $0.events.dropFirst(stop + 1).contains {
                $0.phase == "recording" && $0.item == stock.recording && $0.authorized == true && $0.status == 200
            }
        }
        XCTAssertEqual(returned.events.filter { $0.phase == "start" }.map(\.session), [session])
        XCTAssertEqual(returned.events.filter { $0.phase == "stop" }.map(\.session), [session])
        XCTAssertTrue(episode.isHittable, app.debugDescription)
        XCTAssertEqual(episode.label, label)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
            "dvr.recording.watched", returned.viewerPlayed ? "Mark Unwatched" : "Mark Watched")).firstMatch.waitForExistence(timeout: 5))
        tap(details.buttons.firstMatch)
        XCTAssertTrue(recordings.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(row.isHittable, app.debugDescription)
        let finished = try await state()
        XCTAssertTrue(finished.playedWrites.isEmpty)
        XCTAssertTrue(finished.peerPlayed)
        XCTAssertEqual(finished.recordingWrites, 0)
        XCTAssertEqual(finished.tunerOpens, stock.initialTunerOpens)
    }

    // Pinned Recordings opens exact item Details. Its Episode action opens the item's own SeriesId.
    @MainActor
    func testStockJellyfinCompletedRecordingOpensItsOwnSavedSeriesAndReturns() async throws {
        struct Receipt: Decodable {
            struct Read: Decodable {
                let path: String
                let viewer: String?
                let authorized: Bool
                let status: Int
                let substitute: Bool?
            }

            let viewer: String
            let recording: String
            let title: String
            let sibling: String
            let series: String
            let seriesTitle: String
            let season: String
            let seasonTitle: String
            let reads: [Read]
            let writes: [String]
            let playback: [String]
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_DVR_SERIES_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_DVR_SERIES_PASSWORD"], let key = env["MOONFIN_DVR_SERIES_KEY"] else {
            throw XCTSkip("Run with the stock Jellyfin saved Series navigation fixture.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let stock = try await state()
        let episodePath = "/LiveTv/Recordings/" + stock.recording
        let seriesPath = "/Items/" + stock.series
        let app = openStockRecordingDetails(address: address, password: password, title: stock.title)
        defer { app.terminate() }
        let details = app.navigationBars[stock.title]
        let recordings = app.navigationBars["Recordings"]
        let goToSeries = app.buttons["dvr.recording.goToSeries"].firstMatch
        let recordingAlert = app.alerts["Recordings"]
        let catalogDetails = app.navigationBars["Details"]

        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        reveal(goToSeries, in: app)
        XCTAssertTrue(goToSeries.isHittable, app.debugDescription)
        let initial = try await state()
        XCTAssertTrue(initial.reads.contains {
            $0.path == episodePath && $0.viewer == stock.viewer && $0.authorized && $0.status == 200
        })
        XCTAssertFalse(initial.reads.contains { $0.path == seriesPath })

        for denial in ["deny-series", "mismatch-series"] {
            let before = try await state(denial)
            tap(goToSeries)
            XCTAssertTrue(recordingAlert.waitForExistence(timeout: 8), app.debugDescription)
            tap(recordingAlert.buttons["OK"])
            XCTAssertTrue(details.exists && !catalogDetails.exists, app.debugDescription)
            let refused = try await state()
            let reads = refused.reads.dropFirst(before.reads.count)
            XCTAssertTrue(reads.contains {
                $0.path == episodePath && $0.viewer == stock.viewer && $0.authorized && $0.status == 200
            })
            XCTAssertTrue(reads.contains { event in
                event.path == seriesPath && event.viewer == stock.viewer && event.authorized
                    && (denial == "deny-series" ? event.status == 403 : event.status == 200 && event.substitute == true)
            })
            XCTAssertTrue(refused.writes.isEmpty && refused.playback.isEmpty)
        }

        let before = try await state("allow-series")
        tap(goToSeries)
        XCTAssertTrue(catalogDetails.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[stock.seriesTitle].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        let season = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", stock.seasonTitle)).firstMatch
        reveal(season, in: app)
        tap(season)

        let episode = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", stock.title)).firstMatch
        let sibling = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", stock.sibling)).firstMatch
        reveal(episode, in: app)
        XCTAssertTrue(episode.exists && sibling.exists, app.debugDescription)
        let browsed = try await state()
        let reads = browsed.reads.dropFirst(before.reads.count)
        for path in [episodePath, seriesPath, "/Shows/" + stock.series + "/Seasons", "/Shows/" + stock.series + "/Episodes"] {
            XCTAssertTrue(reads.contains {
                $0.path == path && $0.viewer == stock.viewer && $0.authorized && $0.status == 200 && $0.substitute != true
            }, "Missing authorized read for \(path).")
        }
        XCTAssertFalse(reads.contains { $0.path.contains("/Shows/") && !$0.path.hasPrefix("/Shows/" + stock.series + "/") })
        XCTAssertTrue(browsed.writes.isEmpty && browsed.playback.isEmpty)

        tap(catalogDetails.buttons.firstMatch)
        XCTAssertTrue(season.waitForExistence(timeout: 8), app.debugDescription)
        tap(catalogDetails.buttons.firstMatch)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(goToSeries.exists, app.debugDescription)
        tap(details.buttons.firstMatch)
        XCTAssertTrue(recordings.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons[stock.title].firstMatch.exists, app.debugDescription)
        let final = try await state()
        XCTAssertTrue(final.writes.isEmpty && final.playback.isEmpty)
    }

    // Pinned saved recording Details opens Add to Playlist with the selected raw item ID.
    @MainActor
    func testStockJellyfinAddsOnlyTheExactCompletedDVRRecordingToAnOwnedPrivatePlaylist() async throws {
        struct Receipt: Decodable {
            struct Member: Decodable, Equatable {
                let id: String
                let type: String
                let series: String
                let season: String
                let entry: String?
            }

            struct Event: Decodable {
                let method: String
                let path: String
                let status: Int
                let authorized: Bool
                let viewer: String?
                let item: String?
                let ordered: Bool
                let staleVisibility: Bool
            }

            let viewer: String
            let recording: String
            let title: String
            let series: String
            let season: String
            let playlist: String
            let publicPlaylist: String
            let peerPlaylist: String
            let initial: [Member]
            let members: [Member]
            let events: [Event]
            let playback: [String]
            let otherWrites: [String]
            let tunerOpens: Int

            var adds: [Event] { events.filter { $0.method == "POST" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_DVR_PLAYLIST_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_DVR_PLAYLIST_PASSWORD"], let key = env["MOONFIN_DVR_PLAYLIST_KEY"] else {
            throw XCTSkip("Run with the stock Jellyfin completed DVR playlist fixture.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(8)
            var value = try await state()
            while !predicate(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                value = try await state()
            }
            XCTAssertTrue(predicate(value), "Expected the exact authorized playlist request.")
            return value
        }

        let stock = try await state()
        let episodePath = "/LiveTv/Recordings/" + stock.recording
        let choicesPath = "/Playlists/" + stock.playlist
        let app = openStockRecordingDetails(address: address, password: password, title: stock.title)
        defer { app.terminate() }
        let details = app.navigationBars[stock.title]
        let recordings = app.navigationBars["Recordings"]
        let add = app.buttons["dvr.recording.playlist"].firstMatch
        let picker = app.navigationBars["Add to Playlist"]
        let cancel = picker.buttons["Cancel"]
        let owned = app.buttons["library-list.item." + stock.playlist]
        let publicList = app.buttons["library-list.item." + stock.publicPlaylist]
        let peerList = app.buttons["library-list.item." + stock.peerPlaylist]

        func openPicker() {
            reveal(add, in: app)
            tap(add)
            XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(owned.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(publicList.exists || peerList.exists, app.debugDescription)
        }

        func dismissPicker() {
            tap(cancel)
            XCTAssertTrue(picker.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(details.exists, app.debugDescription)
        }

        func expectUnchanged(_ receipt: Receipt) {
            XCTAssertEqual(receipt.members, stock.initial)
            XCTAssertTrue(receipt.adds.isEmpty && receipt.playback.isEmpty && receipt.otherWrites.isEmpty)
            XCTAssertEqual(receipt.tunerOpens, stock.tunerOpens)
        }

        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["dvr.recording.goToSeries"].exists && app.buttons["dvr.recording.watched"].exists, app.debugDescription)
        openPicker()
        dismissPicker()
        expectUnchanged(try await state())

        openPicker()
        let beforeRefusal = try await state("deny-recording")
        tap(owned)
        let refused = try await observed { receipt in
            receipt.events.dropFirst(beforeRefusal.events.count).contains {
                $0.path == episodePath && $0.viewer == stock.viewer && $0.authorized && $0.status == 403
            }
        }
        expectUnchanged(refused)
        XCTAssertTrue(picker.exists && cancel.wait(for: \.isEnabled, toEqual: true, timeout: 5), app.debugDescription)
        dismissPicker()
        _ = try await state("allow")

        openPicker()
        let beforeVisibilityChange = try await state("stale-private")
        tap(owned)
        let stale = try await observed { receipt in
            receipt.events.dropFirst(beforeVisibilityChange.events.count).contains {
                $0.path == choicesPath && $0.authorized && $0.staleVisibility
            }
        }
        expectUnchanged(stale)
        XCTAssertTrue(picker.exists && cancel.wait(for: \.isEnabled, toEqual: true, timeout: 5), app.debugDescription)
        dismissPicker()
        _ = try await state("allow")

        openPicker()
        let beforeAdd = try await state()
        tap(owned)
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(details.exists, app.debugDescription)
        let after = try await state()
        let events = Array(after.events.dropFirst(beforeAdd.events.count))
        XCTAssertEqual(after.adds.count, 1)
        let mutation = try XCTUnwrap(events.firstIndex { $0.method == "POST" })
        XCTAssertEqual(events[mutation].item, stock.recording)
        XCTAssertEqual(events[mutation].path, choicesPath + "/Items")
        XCTAssertTrue(events[mutation].authorized && (200..<300).contains(events[mutation].status))
        let viewerItems = "/Users/" + stock.viewer + "/Items/"
        let requiredReads = [episodePath, viewerItems + stock.recording, viewerItems + stock.series, viewerItems + stock.season]
        for path in requiredReads {
            XCTAssertTrue(events.prefix(mutation).contains {
                $0.path == path && $0.viewer == stock.viewer && $0.authorized && $0.status == 200
            }, "Missing exact authorized seed read for \(path).")
        }
        for read in [events.prefix(mutation), events.dropFirst(mutation + 1)] {
            XCTAssertTrue(read.contains {
                $0.path == choicesPath + "/Items" && $0.viewer == stock.viewer && $0.ordered && $0.status == 200 && $0.authorized
            })
        }
        XCTAssertEqual(Array(after.members.dropLast()), stock.initial)
        XCTAssertEqual(after.members.count, stock.initial.count + 1)
        let appended = try XCTUnwrap(after.members.last)
        XCTAssertEqual(appended.id, stock.recording)
        XCTAssertEqual(appended.type, "Episode")
        XCTAssertEqual(appended.series, stock.series)
        XCTAssertEqual(appended.season, stock.season)
        XCTAssertTrue(after.playback.isEmpty && after.otherWrites.isEmpty)
        XCTAssertEqual(after.tunerOpens, stock.tunerOpens)
        tap(details.buttons.firstMatch)
        XCTAssertTrue(recordings.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons[stock.title].firstMatch.exists, app.debugDescription)
    }

    @MainActor
    private func openStockRecordingDetails(address: String, password: String, title: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let fields = [(app.textFields["login.address"], address), (app.textFields["login.username"], "dvr-viewer"),
                      (app.secureTextFields["login.password"], password)]
        for (field, value) in fields {
            reveal(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))
        let skipPasswordSave = app.buttons["Not Now"]
        if skipPasswordSave.waitForExistence(timeout: 3) { skipPasswordSave.tap() }
        let libraries = app.tabBars.buttons["Libraries"]
        let liveTV = app.navigationBars["Libraries"].buttons["Live TV"]
        for _ in 0..<3 where !liveTV.exists {
            tap(libraries)
            if liveTV.waitForExistence(timeout: 2) { break }
        }
        tap(liveTV)
        tap(app.buttons["Recordings"])
        tap(app.buttons[title].firstMatch)
        return app
    }

    #else
    @MainActor
    func testAppleTVRemoteReturnsFromGrowingDVRToItsExactCompletedRecording() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_DVR_FINISH_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = env["MOONFIN_DVR_FINISH_KEY"] else {
            throw XCTSkip("Run with the seeded stock Apple TV DVR completion fixture.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> DVRFinishReceipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(DVRFinishReceipt.self, from: data)
        }

        func wait(_ explanation: String, seconds: Int = 20,
                  until predicate: (DVRFinishReceipt) -> Bool) async throws -> DVRFinishReceipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(350))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), explanation)
            return receipt
        }

        let stock = try await state()
        let item = stock.recording
        let initial = stock.initial
        XCTAssertEqual(initial.id, item)
        XCTAssertEqual(initial.type, "Recording")
        XCTAssertEqual(initial.recordingStatus, "InProgress")
        XCTAssertEqual(initial.fileSource, item)
        XCTAssertEqual(stock.initialTunerOpens, 1)
        let timer = try XCTUnwrap(initial.timer)
        let neighbor = try XCTUnwrap(initial.neighbor)
        XCTAssertEqual(neighbor.status, "New")
        XCTAssertNotEqual(neighbor.id, timer)
        XCTAssertFalse(stock.peerPlayed)

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(stock.viewer)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        func expectFocus(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription, file: file, line: line)
        }
        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(control) { remote.press(direction) }
            expectFocus(control, file: file, line: line)
            remote.press(.select)
        }

        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !focused(home) && !focused(libraries) { remote.press(.up) }
        if !focused(libraries) { remote.press(.right) }
        expectFocus(libraries)
        let liveTV = app.navigationBars["Libraries"].buttons
            .matching(NSPredicate(format: "label IN %@", ["tv", "Live TV"])).firstMatch
        if !liveTV.waitForExistence(timeout: 2) { remote.press(.select) }
        select(liveTV, moving: [.down, .up, .left, .left, .left])
        select(app.cells["Recordings"].firstMatch, moving: [.down, .down, .up])
        select(app.cells["All Recordings"].firstMatch, moving: [.down, .up])
        let growingRow = app.buttons[initial.title].firstMatch
        select(growingRow, moving: [.down, .up])
        let growingDetails = app.navigationBars[initial.title]
        let primary = element("dvr.recording.play")
        let watched = element("dvr.recording.watched")
        let restart = element("dvr.recording.restart")
        let goToSeries = element("dvr.recording.goToSeries")
        let episodeContext = element("dvr.recording.episodeContext")
        XCTAssertTrue(growingDetails.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(watched.exists || goToSeries.exists || episodeContext.exists, app.debugDescription)
        XCTAssertEqual(primary.label, "Play")
        select(primary, moving: [.up, .down, .down])

        let active = try await wait("The original viewer starts and advances in the exact growing recording.") {
            $0.current.recordingStatus == "InProgress" && $0.events.contains {
                $0.phase == "progress" && $0.item == item && $0.source != item && $0.source != nil
                    && $0.authorized == true && ($0.ticks ?? 0) > 0
            }
        }
        let start = try XCTUnwrap(active.events.first { $0.phase == "start" })
        let session = try XCTUnwrap(start.session)
        let source = try XCTUnwrap(start.source)
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.status, 204)
        XCTAssertNotEqual(source, item)
        XCTAssertTrue(active.sources.contains { $0.id == source && $0.infinite == true && $0.tuner == nil })
        XCTAssertTrue(active.events.contains { $0.phase == "timer" && $0.timer == timer && $0.viewer == stock.viewer
            && $0.authorized == true && $0.status == 200 })
        XCTAssertTrue(try hasRecordingPixels(), "The original player must display the real growing stock recording.")

        let completed = try await wait("Stock naturally completes the same airing.", seconds: 130) {
            $0.current.type == "Episode" && $0.current.timer == nil && ($0.current.runtime ?? 0) > 0
        }
        XCTAssertEqual(completed.current.id, item)
        XCTAssertEqual(completed.current.title, initial.episodeTitle)
        XCTAssertEqual(completed.current.fileSource, item)
        XCTAssertEqual(completed.current.series, initial.title)
        XCTAssertEqual(completed.current.season, 3)
        XCTAssertEqual(completed.current.episode, 7)
        XCTAssertGreaterThan(completed.current.fileBytes, initial.fileBytes)
        XCTAssertFalse(completed.events.contains { $0.phase == "stop" || $0.phase == "stopPending" })

        remote.press(.menu)
        let pending = try await wait("Menu submits the original Stop without replacing its playback.") {
            $0.events.contains { $0.phase == "stopPending" && $0.item == item && $0.source == source
                && $0.session == session && $0.authorized == true }
        }
        XCTAssertTrue(growingDetails.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(primary.exists && !primary.isEnabled, app.debugDescription)
        XCTAssertFalse(watched.exists || goToSeries.exists || episodeContext.exists, app.debugDescription)
        XCTAssertFalse(pending.events.contains { $0.phase == "stop" || ($0.phase == "detailState" && $0.type == "Episode") })

        _ = try await state("release")
        let returned = try await wait("The original accepted Stop precedes one authorized completed Details read.") {
            guard let stop = $0.events.firstIndex(where: {
                $0.phase == "stop" && $0.session == session && $0.item == item && $0.source == source
                    && $0.authorized == true && $0.status == 204
            }) else { return false }
            return $0.events.dropFirst(stop + 1).contains { $0.phase == "detailState" && $0.type == "Episode"
                && $0.item == item && $0.viewer == stock.viewer && $0.authorized == true && $0.status == 200 }
        }
        let details = app.navigationBars[completed.current.title]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(episodeContext.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(episodeContext.label, "\(initial.title) • S3 E7")
        XCTAssertTrue(app.staticTexts["Duration"].exists, app.debugDescription)
        XCTAssertTrue(goToSeries.exists, app.debugDescription)
        XCTAssertEqual(watched.label, returned.viewerPlayed ? "Mark Unwatched" : "Mark Watched")
        XCTAssertEqual(element("dvr.recording.favorite").label, "Add to Favorites")
        let resume = (returned.current.bookmark ?? 0) > 0 && (returned.current.bookmark ?? 0) < (returned.current.runtime ?? 0)
        XCTAssertEqual(primary.label, resume ? "Resume" : "Play")
        XCTAssertEqual(restart.exists, resume)
        expectFocus(primary)

        remote.press(.menu)
        XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.navigationBars["All Recordings"].exists, app.debugDescription)
        let completedRow = app.buttons[completed.current.title].firstMatch
        expectFocus(completedRow)
        XCTAssertFalse(growingRow.exists, app.debugDescription)
        let final = try await state()
        XCTAssertEqual(final.events.filter { $0.phase == "start" }.map(\.session), [session])
        XCTAssertEqual(final.events.filter { $0.phase == "stop" }.map(\.session), [session])
        XCTAssertEqual(final.events.filter { $0.phase == "stopPending" }.map(\.session), [session])
        XCTAssertEqual(final.events.filter { $0.phase == "detailState" && $0.type == "Episode" }.map(\.item), [item])
        XCTAssertEqual(final.events.filter { $0.phase == "timer" }.map(\.timer), [timer])
        XCTAssertTrue(final.events.allSatisfy { $0.phase != "playedWrite" && $0.phase != "close" })
        XCTAssertEqual(final.recordingWrites, 0)
        XCTAssertEqual(final.tunerOpens, 1)
        XCTAssertEqual(final.peerPlayed, stock.peerPlayed)
        XCTAssertEqual(final.current.peerFavorite, initial.peerFavorite)
        XCTAssertEqual(final.current.peerBookmark, initial.peerBookmark)
        XCTAssertEqual(final.current.neighbor, neighbor)
    }

    // The pinned Details Watched action keeps the remote focus when Restart leaves.
    @MainActor
    func testAppleTVRemoteTogglesOnlyTheExactCompletedRecordingWatchedStatus() async throws {
        struct Receipt: Decodable {
            struct Snapshot: Decodable, Equatable {
                let watched: Bool?
                let bookmark: Int64?
                let favorite: Bool?
            }

            struct Event: Decodable {
                let action: String
                let item: String
                let status: Int
                let viewer: String
                let authorized: Bool
                let watched: Bool?
            }

            let viewer: String
            let recording: String
            let title: String
            let liveTitle: String
            let owner: Snapshot
            let peer: Snapshot
            let neighborOwner: Snapshot
            let neighborPeer: Snapshot
            let live: Snapshot
            let liveTimer: String
            let liveStatus: String
            let liveBytes: Int
            let tunerOpens: Int
            let events: [Event]
            let playback: [String]
            let otherWrites: [String]

            var writes: [Event] { events.filter { $0.action == "POST" || $0.action == "DELETE" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_TV_DVR_WATCHED_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = env["MOONFIN_TV_DVR_WATCHED_KEY"] else {
            throw XCTSkip("Run with the seeded stock Apple TV completed DVR Watched fixture.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let stock = try await state()
        XCTAssertEqual(stock.owner.watched, false)
        XCTAssertGreaterThan(stock.owner.bookmark ?? 0, 0)
        XCTAssertEqual(stock.peer.watched, true)
        XCTAssertEqual(stock.liveStatus, "InProgress")
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(stock.viewer)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func expectFocus(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription, file: file, line: line)
        }

        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(control) { remote.press(direction) }
            expectFocus(control, file: file, line: line)
            remote.press(.select)
        }

        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !focused(home) && !focused(libraries) { remote.press(.up) }
        if !focused(libraries) { remote.press(.right) }
        expectFocus(libraries)
        let liveTV = app.navigationBars["Libraries"].buttons
            .matching(NSPredicate(format: "label IN %@", ["tv", "Live TV"])).firstMatch
        if !liveTV.waitForExistence(timeout: 2) { remote.press(.select) }
        select(liveTV, moving: [.down, .up, .left, .left, .left])
        select(app.cells["Recordings"].firstMatch, moving: [.down, .down, .up])
        select(app.cells["All Recordings"].firstMatch, moving: [.down, .up])

        let recordings = app.navigationBars["All Recordings"]
        let details = app.navigationBars[stock.title]
        let watched = app.buttons["dvr.recording.watched"].firstMatch
        let restart = app.buttons["dvr.recording.restart"].firstMatch
        let goToSeries = app.buttons["dvr.recording.goToSeries"].firstMatch
        let down = Array(repeating: XCUIRemote.Button.down, count: 8)
        let up = Array(repeating: XCUIRemote.Button.up, count: 6)

        func focusRecordingRow(_ title: String) {
            let row = app.buttons[title].firstMatch
            let cell = app.cells[title].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
            for direction in down + up where !focused(row) && !focused(cell) { remote.press(direction) }
            XCTAssertTrue(focused(row) || focused(cell), app.debugDescription)
        }

        func openRecording(_ title: String) {
            focusRecordingRow(title)
            remote.press(.select)
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8), app.debugDescription)
        }

        func returnToRecordingRow(_ title: String) {
            remote.press(.menu)
            XCTAssertTrue(app.navigationBars[title].waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(recordings.exists, app.debugDescription)
            let row = app.buttons[title].firstMatch
            let cell = app.cells[title].firstMatch
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(row) || focused(cell) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
        }

        func expectIndependentState(_ receipt: Receipt) {
            XCTAssertEqual(receipt.peer, stock.peer)
            XCTAssertEqual(receipt.neighborOwner, stock.neighborOwner)
            XCTAssertEqual(receipt.neighborPeer, stock.neighborPeer)
            XCTAssertEqual(receipt.live, stock.live)
            XCTAssertEqual(receipt.liveTimer, stock.liveTimer)
            XCTAssertEqual(receipt.liveStatus, "InProgress")
            XCTAssertGreaterThanOrEqual(receipt.liveBytes, stock.liveBytes)
            XCTAssertEqual(receipt.tunerOpens, stock.tunerOpens)
            XCTAssertTrue(receipt.playback.isEmpty && receipt.otherWrites.isEmpty)
        }

        func expectWrite(_ verb: String, watched expected: Bool, count: Int) async throws {
            let receipt = try await state()
            XCTAssertEqual(receipt.writes.count, count)
            let event = try XCTUnwrap(receipt.writes.last)
            XCTAssertEqual(event.action, verb)
            XCTAssertEqual(event.item, stock.recording)
            XCTAssertEqual(event.viewer, stock.viewer)
            XCTAssertTrue(event.authorized && (200..<300).contains(event.status))
            XCTAssertEqual(receipt.owner.watched, expected)
            let writeIndex = try XCTUnwrap(receipt.events.lastIndex { $0.action == verb })
            XCTAssertTrue(receipt.events.dropFirst(writeIndex + 1).contains {
                $0.action == "GET" && $0.item == stock.recording && $0.viewer == stock.viewer
                    && $0.authorized && $0.status == 200 && $0.watched == expected
            })
            expectIndependentState(receipt)
        }

        openRecording(stock.title)
        XCTAssertTrue(watched.wait(for: \.label, toEqual: "Mark Watched", timeout: 8), app.debugDescription)
        XCTAssertTrue(restart.exists && goToSeries.exists, app.debugDescription)
        returnToRecordingRow(stock.title)
        let passive = try await state()
        XCTAssertTrue(passive.writes.isEmpty)
        expectIndependentState(passive)

        openRecording(stock.title)
        let before = try await state("deny-recording")
        select(watched, moving: down + up)
        let alert = app.alerts["Recordings"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        select(alert.buttons["OK"].firstMatch, moving: [.down, .up])
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(details.exists && watched.label == "Mark Watched" && restart.exists, app.debugDescription)
        let refused = try await state()
        XCTAssertTrue(refused.writes.isEmpty)
        XCTAssertTrue(refused.events.dropFirst(before.events.count).contains {
            $0.action == "GET" && $0.item == stock.recording && $0.viewer == stock.viewer
                && $0.authorized && $0.status == 403
        })
        XCTAssertEqual(refused.owner, stock.owner)
        expectIndependentState(refused)

        _ = try await state("allow-recording")
        select(watched, moving: down + up)
        XCTAssertTrue(watched.wait(for: \.label, toEqual: "Mark Unwatched", timeout: 8), app.debugDescription)
        XCTAssertTrue(restart.waitForNonExistence(timeout: 8), app.debugDescription)
        expectFocus(watched)
        try await expectWrite("POST", watched: true, count: 1)

        remote.press(.select)
        XCTAssertTrue(watched.wait(for: \.label, toEqual: "Mark Watched", timeout: 8), app.debugDescription)
        expectFocus(watched)
        XCTAssertTrue(goToSeries.exists, app.debugDescription)
        try await expectWrite("DELETE", watched: false, count: 2)
        returnToRecordingRow(stock.title)

        openRecording(stock.liveTitle)
        XCTAssertTrue(element("dvr.recording.play").exists, app.debugDescription)
        XCTAssertFalse(watched.exists || goToSeries.exists, app.debugDescription)
        returnToRecordingRow(stock.liveTitle)
        let final = try await state()
        XCTAssertEqual(final.writes.map(\.action), ["POST", "DELETE"])
        XCTAssertGreaterThan(final.liveBytes, stock.liveBytes)
        expectIndependentState(final)
    }

    // Pinned saved recording Details sends only the selected completed Episode to a playlist.
    @MainActor
    func testAppleTVRemoteAddsOnlyItsExactCompletedDVRRecordingToAnOwnedPrivatePlaylist() async throws {
        struct Receipt: Decodable {
            struct Member: Decodable, Equatable {
                let id: String
                let type: String
                let series: String
                let season: String
                let entry: String?
            }

            struct Event: Decodable {
                let method: String
                let path: String
                let status: Int
                let authorized: Bool
                let viewer: String?
                let item: String?
                let ordered: Bool
                let staleVisibility: Bool
            }

            let viewer: String
            let recording: String
            let title: String
            let series: String
            let season: String
            let playlist: String
            let publicPlaylist: String
            let peerPlaylist: String
            let liveTitle: String
            let liveTimer: String
            let liveStatus: String
            let initial: [Member]
            let members: [Member]
            let events: [Event]
            let playback: [String]
            let otherWrites: [String]
            let tunerOpens: Int

            var adds: [Event] { events.filter { $0.method == "POST" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_DVR_PLAYLIST_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = env["MOONFIN_DVR_PLAYLIST_KEY"] else {
            throw XCTSkip("Run with the seeded stock Jellyfin Apple TV DVR playlist fixture.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(8)
            var value = try await state()
            while !predicate(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                value = try await state()
            }
            XCTAssertTrue(predicate(value), "Expected the exact authorized playlist request.")
            return value
        }

        let stock = try await state()
        XCTAssertEqual(stock.liveStatus, "InProgress")
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(stock.viewer)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func expectFocus(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription, file: file, line: line)
        }

        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(control) { remote.press(direction) }
            expectFocus(control, file: file, line: line)
            remote.press(.select)
        }

        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !focused(home) && !focused(libraries) { remote.press(.up) }
        if !focused(libraries) { remote.press(.right) }
        expectFocus(libraries)
        let liveTV = app.navigationBars["Libraries"].buttons
            .matching(NSPredicate(format: "label IN %@", ["tv", "Live TV"])).firstMatch
        if !liveTV.waitForExistence(timeout: 2) { remote.press(.select) }
        select(liveTV, moving: [.down, .up, .left, .left, .left])
        select(app.cells["Recordings"].firstMatch, moving: [.down, .down, .up])
        select(app.cells["All Recordings"].firstMatch, moving: [.down, .up])

        let recordings = app.navigationBars["All Recordings"]
        let details = app.navigationBars[stock.title]
        let picker = app.navigationBars["Add to Playlist"]
        let add = app.buttons["dvr.recording.playlist"].firstMatch
        let watched = app.buttons["dvr.recording.watched"].firstMatch
        let goToSeries = app.buttons["dvr.recording.goToSeries"].firstMatch
        let owned = app.buttons["library-list.item." + stock.playlist].firstMatch
        let verify = app.buttons["library-list.verify-recording"].firstMatch
        let choicesPath = "/Playlists/" + stock.playlist
        let moveList = Array(repeating: XCUIRemote.Button.down, count: 8) + Array(repeating: .up, count: 6)

        func selectRecording(_ title: String) {
            select(app.buttons[title].firstMatch, moving: moveList)
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8), app.debugDescription)
        }

        func returnToRecordingRow(_ title: String) {
            remote.press(.menu)
            XCTAssertTrue(app.navigationBars[title].waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(recordings.exists, app.debugDescription)
            expectFocus(app.buttons[title].firstMatch)
        }

        func openPicker() {
            select(add, moving: moveList)
            XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(owned.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.buttons["library-list.item." + stock.publicPlaylist].exists
                           || app.buttons["library-list.item." + stock.peerPlaylist].exists, app.debugDescription)
        }

        func expectPickerReturn() {
            XCTAssertTrue(picker.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(details.exists && watched.exists && goToSeries.exists, app.debugDescription)
            expectFocus(add)
        }

        func expectIndependentState(_ current: Receipt) {
            XCTAssertTrue(current.playback.isEmpty && current.otherWrites.isEmpty)
            XCTAssertEqual(current.liveStatus, stock.liveStatus)
            XCTAssertEqual(current.liveTimer, stock.liveTimer)
            XCTAssertEqual(current.tunerOpens, stock.tunerOpens)
        }

        func expectUnchanged(_ current: Receipt) {
            XCTAssertEqual(current.members, stock.initial)
            XCTAssertTrue(current.adds.isEmpty)
            expectIndependentState(current)
        }

        selectRecording(stock.liveTitle)
        XCTAssertTrue(element("dvr.recording.play").exists, app.debugDescription)
        XCTAssertFalse(add.exists, app.debugDescription)
        returnToRecordingRow(stock.liveTitle)
        selectRecording(stock.title)
        XCTAssertTrue(watched.exists && goToSeries.exists, app.debugDescription)

        openPicker()
        remote.press(.menu)
        expectPickerReturn()
        expectUnchanged(try await state())

        openPicker()
        let beforeRefusal = try await state("stale-private")
        select(owned, moving: moveList)
        let refused = try await observed {
            $0.events.dropFirst(beforeRefusal.events.count).contains {
                $0.path == choicesPath && $0.authorized && $0.staleVisibility
            }
        }
        expectUnchanged(refused)
        XCTAssertTrue(picker.exists && owned.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        expectPickerReturn()

        _ = try await state("allow")
        openPicker()
        let beforeAdd = try await state("verify-after-add")
        select(owned, moving: moveList)
        XCTAssertTrue(verify.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(picker.exists && !owned.isEnabled, app.debugDescription)
        let uncertain = try await state()
        let beforeVerify = Array(uncertain.events.dropFirst(beforeAdd.events.count))
        XCTAssertEqual(uncertain.adds.count, 1)
        let mutation = try XCTUnwrap(beforeVerify.firstIndex { $0.method == "POST" })
        let write = beforeVerify[mutation]
        XCTAssertEqual(write.item, stock.recording)
        XCTAssertEqual(write.path, choicesPath + "/Items")
        XCTAssertTrue(write.authorized && (200..<300).contains(write.status))
        let viewerItems = "/Users/" + stock.viewer + "/Items/"
        let requiredReads = ["/LiveTv/Recordings/" + stock.recording, viewerItems + stock.recording,
                             viewerItems + stock.series, viewerItems + stock.season]
        for path in requiredReads {
            XCTAssertTrue(beforeVerify.prefix(mutation).contains {
                $0.path == path && $0.viewer == stock.viewer && $0.authorized && $0.status == 200
            }, "Missing exact authorized seed read for \(path).")
        }

        func orderedRead(_ event: Receipt.Event, status: Int) -> Bool {
            event.method == "GET" && event.path == choicesPath + "/Items" && event.viewer == stock.viewer
                && event.ordered && event.authorized && event.status == status
        }

        XCTAssertTrue(beforeVerify.prefix(mutation).contains { orderedRead($0, status: 200) })
        XCTAssertTrue(beforeVerify.dropFirst(mutation + 1).contains { orderedRead($0, status: 503) })
        select(verify, moving: [.down, .up, .down])
        expectPickerReturn()
        let after = try await state()
        XCTAssertEqual(after.adds.count, 1)
        XCTAssertTrue(after.events.dropFirst(uncertain.events.count).contains { orderedRead($0, status: 200) })
        XCTAssertEqual(Array(after.members.dropLast()), stock.initial)
        XCTAssertEqual(after.members.count, stock.initial.count + 1)
        let appended = try XCTUnwrap(after.members.last)
        XCTAssertEqual(appended.id, stock.recording)
        XCTAssertEqual(appended.type, "Episode")
        XCTAssertEqual(appended.series, stock.series)
        XCTAssertEqual(appended.season, stock.season)
        expectIndependentState(after)
        returnToRecordingRow(stock.title)
    }

    // The pinned TV Select opens saved recording Details, whose Episode action follows its own SeriesId.
    @MainActor
    func testAppleTVRemoteOpensItsExactCompletedDVRSeriesAndReturns() async throws {
        struct Receipt: Decodable {
            struct Read: Decodable {
                let path: String
                let viewer: String?
                let authorized: Bool
                let status: Int
                let substitute: Bool
                let pending: Bool
            }

            let viewer: String
            let recording: String
            let title: String
            let siblingID: String
            let series: String
            let seriesTitle: String
            let season: String
            let seasonTitle: String
            let reads: [Read]
            let writes: [String]
            let playback: [String]
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_DVR_SERIES_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = env["MOONFIN_DVR_SERIES_KEY"] else {
            throw XCTSkip("Run with the seeded stock Jellyfin Apple TV saved Series navigation fixture.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func awaitState(_ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(10)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), "Missing expected authorized DVR requests.")
            return receipt
        }

        let stock = try await state()
        let episodePath = "/LiveTv/Recordings/" + stock.recording
        let seriesPath = "/Items/" + stock.series
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(stock.viewer)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func expectFocus(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription, file: file, line: line)
        }

        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(control) { remote.press(direction) }
            expectFocus(control, file: file, line: line)
            remote.press(.select)
        }

        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !focused(home) && !focused(libraries) { remote.press(.up) }
        if !focused(libraries) { remote.press(.right) }
        expectFocus(libraries)
        let liveTV = app.navigationBars["Libraries"].buttons
            .matching(NSPredicate(format: "label IN %@", ["tv", "Live TV"])).firstMatch
        if !liveTV.waitForExistence(timeout: 2) { remote.press(.select) }
        select(liveTV, moving: [.down, .up, .left, .left, .left])
        select(app.cells["Recordings"].firstMatch, moving: [.down, .down, .up])
        select(app.cells["All Recordings"].firstMatch, moving: [.down, .up])

        let recordings = app.navigationBars["All Recordings"]
        let row = app.buttons[stock.title].firstMatch
        let rowCell = app.cells[stock.title].firstMatch
        let details = app.navigationBars[stock.title]
        let seriesAction = element("dvr.recording.goToSeries")
        let alert = app.alerts["Recordings"]
        let catalogDetails = app.navigationBars["Details"]
        let season = element("catalog.item." + stock.season)
        let seriesTitle = app.staticTexts[stock.seriesTitle].firstMatch
        let down = Array(repeating: XCUIRemote.Button.down, count: 8)
        let up = Array(repeating: XCUIRemote.Button.up, count: 6)

        func rowHasFocus() -> Bool { focused(row) || focused(rowCell) }

        func expectRecordingRowFocus() {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in rowHasFocus() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
        }

        func openRecording() {
            XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
            for direction in down + up where !rowHasFocus() { remote.press(direction) }
            expectRecordingRowFocus()
            remote.press(.select)
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(seriesAction.exists, app.debugDescription)
        }
        func returnToRecordingRow() {
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(recordings.exists, app.debugDescription)
            expectRecordingRowFocus()
        }

        openRecording()
        returnToRecordingRow()
        let passive = try await state()
        XCTAssertTrue(passive.reads.contains {
            $0.path == episodePath && $0.viewer == stock.viewer && $0.authorized && $0.status == 200
        })
        XCTAssertFalse(passive.reads.contains { $0.path == seriesPath })

        openRecording()
        let beforeHold = try await state("hold-series")
        select(seriesAction, moving: down + up)
        _ = try await awaitState {
            $0.reads.dropFirst(beforeHold.reads.count).contains {
                $0.path == seriesPath && $0.viewer == stock.viewer && $0.authorized && $0.pending
            }
        }
        returnToRecordingRow()
        _ = try await state("release-series")
        let released = try await awaitState {
            $0.reads.dropFirst(beforeHold.reads.count).contains {
                $0.path == seriesPath && $0.viewer == stock.viewer && $0.authorized && !$0.pending && $0.status == 200
            }
        }
        XCTAssertTrue(recordings.exists && !catalogDetails.exists, app.debugDescription)
        XCTAssertTrue(released.playback.isEmpty && released.writes.isEmpty)

        openRecording()
        for refusal in ["deny-series", "mismatch-series"] {
            let before = try await state(refusal)
            select(seriesAction, moving: down + up)
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            select(alert.buttons["OK"].firstMatch, moving: [.down, .up])
            XCTAssertTrue(alert.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(details.exists && !catalogDetails.exists, app.debugDescription)
            let refused = try await state()
            let reads = refused.reads.dropFirst(before.reads.count)
            XCTAssertTrue(reads.contains {
                $0.path == episodePath && $0.viewer == stock.viewer && $0.authorized && $0.status == 200
            })
            XCTAssertTrue(reads.contains { event in
                event.path == seriesPath && event.viewer == stock.viewer && event.authorized
                  && (refusal == "deny-series" ? event.status == 403 : event.status == 200 && event.substitute)
            })
            XCTAssertTrue(refused.playback.isEmpty && refused.writes.isEmpty)
        }

        let beforeSuccess = try await state("allow-series")
        select(seriesAction, moving: down + up)
        XCTAssertTrue(catalogDetails.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(seriesTitle.waitForExistence(timeout: 8), app.debugDescription)
        select(season, moving: down + up)
        XCTAssertTrue(app.staticTexts[stock.seasonTitle].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element("catalog.item." + stock.recording).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element("catalog.item." + stock.siblingID).exists, app.debugDescription)
        let browsed = try await state()
        let reads = browsed.reads.dropFirst(beforeSuccess.reads.count)
        for path in [episodePath, seriesPath, "/Shows/" + stock.series + "/Seasons", "/Shows/" + stock.series + "/Episodes"] {
            XCTAssertTrue(reads.contains {
                $0.path == path && $0.viewer == stock.viewer && $0.authorized && $0.status == 200 && !$0.substitute
            }, "Missing authorized read for \(path).")
        }
        XCTAssertFalse(reads.contains { $0.path.contains("/Shows/") && !$0.path.hasPrefix("/Shows/" + stock.series + "/") })

        remote.press(.menu)
        XCTAssertTrue(seriesTitle.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(season)
        remote.press(.menu)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(seriesAction)
        returnToRecordingRow()
        let final = try await state()
        XCTAssertTrue(final.playback.isEmpty && final.writes.isEmpty)
    }

    @MainActor
    func testAppleTVRemoteWatchesTheExactStockJellyfinActiveRecording() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_ACTIVE_DVR_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let viewerID = environment["MOONFIN_ACTIVE_DVR_USER_ID"],
              let itemID = environment["MOONFIN_ACTIVE_DVR_ITEM"],
              let timerID = environment["MOONFIN_ACTIVE_DVR_TIMER"],
              let sourceID = environment["MOONFIN_ACTIVE_DVR_SOURCE"],
              let authorization = environment["MOONFIN_ACTIVE_DVR_AUTHORIZATION"] else {
            throw XCTSkip("Run the disposable Jellyfin active recording integration on Apple TV.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let account = "jellyfin|\(url.absoluteString)|\(viewerID)"
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", account, "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func element(_ label: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: label).firstMatch
        }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(control) { remote.press(direction) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !focused(home) && !focused(libraries) { remote.press(.up) }
        if !focused(libraries) { remote.press(.right) }
        XCTAssertTrue(focused(libraries), app.debugDescription)
        let liveTV = app.navigationBars["Libraries"].buttons
            .matching(NSPredicate(format: "label IN %@", ["tv", "Live TV"])).firstMatch
        if !liveTV.waitForExistence(timeout: 2) { remote.press(.select) }
        select(liveTV, moving: [.down, .up, .left, .left, .left])
        select(app.cells["Recordings"].firstMatch, moving: [.down, .down, .up])
        select(app.cells["All Recordings"].firstMatch, moving: [.down, .up])
        let title = "Growing DVR Fixture"
        let row = app.buttons[title].firstMatch
        let rowCell = app.cells[title].firstMatch
        func rowHasFocus() -> Bool { focused(row) || focused(rowCell) }
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        for direction in [XCUIRemote.Button.down, .up] where !rowHasFocus() { remote.press(direction) }
        XCTAssertTrue(rowHasFocus(), app.debugDescription)
        let shelfScreenshot = XCUIScreen.main.screenshot()
        let dimensions = try XCTUnwrap(shelfScreenshot.image.cgImage)
        let recordingShelf = XCTAttachment(screenshot: shelfScreenshot)
        recordingShelf.name = "Focused recording at \(dimensions.width) × \(dimensions.height)"
        recordingShelf.lifetime = .keepAlways
        add(recordingShelf)
        let titleLabel = row.staticTexts[title]
        let icon = row.images["record.circle"]
        XCTAssertTrue(titleLabel.exists)
        XCTAssertTrue(icon.exists)
        XCTAssertGreaterThan(titleLabel.frame.width, icon.frame.width,
                             "The focused title needs its own layout width beside the recording symbol.")
        XCTAssertGreaterThanOrEqual(titleLabel.frame.minX - icon.frame.maxX, 20,
                                    "The enlarged tvOS focus symbol needs clearance before the title.")
        remote.press(.select)
        let detail = app.navigationBars[title]
        XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
        let play = element("dvr.recording.play")
        select(play, moving: [.up, .down, .down])

        let first = try await dvrPlaybackPosition(at: url, authorization: authorization, itemID: itemID,
                                                 sourceID: sourceID, viewerID: viewerID, after: 0)
        let next = try await dvrPlaybackPosition(at: url, authorization: authorization, itemID: itemID,
                                                sourceID: sourceID, viewerID: viewerID, after: first + 10_000_000)
        XCTAssertGreaterThan(next, first)
        XCTAssertTrue(try hasRecordingPixels(), "The signed Apple TV player must display the genuine tuner picture.")
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "Siri Remote plays the exact growing DVR recording"
        image.lifetime = .keepAlways
        add(image)

        remote.press(.menu)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(focused(play), app.debugDescription)
        let timerURL = url.appending(path: "LiveTv/Timers").appending(component: timerID)
            .appending(queryItems: [URLQueryItem(name: "UserId", value: viewerID)])
        let timer = try await dvrObject(at: timerURL, authorization: authorization)
        XCTAssertEqual(timer["Id"] as? String, timerID)
        XCTAssertEqual(timer["Status"] as? String, "InProgress")
        XCTAssertTrue(detail.exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(detail.exists, app.debugDescription)
        for _ in 0..<12 where !rowHasFocus() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(rowHasFocus(), app.debugDescription)
    }
    #endif

    @MainActor
    private func dvrPlaybackPosition(at url: URL, authorization: String, itemID: String,
                                     sourceID: String, viewerID: String, after previous: Int64) async throws -> Int64 {
        var request = URLRequest(url: url.appending(path: "Sessions"))
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let deadline = ContinuousClock.now + .seconds(28)
        repeat {
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let sessions = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            for session in sessions where session["Client"] as? String == "Moonfin" && session["UserId"] as? String == viewerID {
                guard let media = session["NowPlayingItem"] as? [String: Any],
                      let id = media["Id"] as? String,
                      id.replacingOccurrences(of: "-", with: "").lowercased() == itemID.lowercased(),
                      let state = session["PlayState"] as? [String: Any],
                      state["MediaSourceId"] as? String == sourceID,
                      state["PlayMethod"] as? String == "Transcode",
                      state["IsPaused"] as? Bool == false,
                      let ticks = state["PositionTicks"] as? Int64, ticks > previous else { continue }
                return ticks
            }
            try await Task.sleep(for: .milliseconds(250))
        } while ContinuousClock.now < deadline
        return try XCTUnwrap(nil, "Jellyfin did not report advancing playback on the exact active recording source.")
    }

    private func dvrObject(at url: URL, authorization: String) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @MainActor
    private func hasRecordingPixels() throws -> Bool {
        let screenshot = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let width = 80
        let height = 160
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(screenshot, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }
        var colored = 0
        for y in 52..<109 {
            for x in 12..<68 {
                let offset = (y * width + x) * 4
                let red = Int(pixels[offset]), green = Int(pixels[offset + 1]), blue = Int(pixels[offset + 2])
                if max(red, green, blue) - min(red, green, blue) > 80 { colored += 1 }
            }
        }
        return colored > 250
    }

    // Pinned DVR Details uses one private Create and Add with the exact completed saved Episode.
    @MainActor
    func testStockJellyfinCreatesOnePrivatePlaylistWithItsExactCompletedDVRRecording() async throws {
        struct Receipt: Decodable {
            struct Member: Decodable, Equatable {
                let id: String
                let type: String
                let series: String
                let season: String
            }

            struct Created: Decodable {
                let id: String
                let name: String
                let isPublic: Bool
                let ownerAuthorized: Bool
                let peerStatus: Int
                let members: [Member]
            }

            struct Event: Decodable {
                let method: String
                let path: String
                let status: Int
                let authorized: Bool
                let viewer: String?
                let ordered: Bool
                let name: String?
                let ids: [String]?
                let isPublic: Bool?
            }

            let viewer: String
            let recording: String
            let title: String
            let series: String
            let season: String
            let existing: String
            let publicList: String
            let peerList: String
            let liveTitle: String
            let liveTimer: String
            let liveStatus: String
            let tunerOpens: Int
            let events: [Event]
            let playback: [String]
            let otherWrites: [String]
            let existingPreserved: Bool
            let created: Created?

            var creates: [Event] { events.filter { $0.method == "POST" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_DVR_CREATE_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = env["MOONFIN_DVR_CREATE_KEY"], let playlistName = env["MOONFIN_DVR_CREATE_NAME"] else {
            throw XCTSkip("Run with the disposable signed stock Jellyfin DVR playlist creation fixture.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(8)
            var value = try await state()
            while !predicate(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                value = try await state()
            }
            XCTAssertTrue(predicate(value), "Expected the exact authenticated DVR request.")
            return value
        }

        let stock = try await state()
        XCTAssertEqual(stock.liveStatus, "InProgress")
        #if os(iOS)
        let password = try XCTUnwrap(env["MOONFIN_DVR_CREATE_PASSWORD"])
        let app = openStockRecordingDetails(address: address, password: password, title: stock.title)
        let recordings = app.navigationBars["Recordings"]
        #else
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let recordings = app.navigationBars["All Recordings"]
        let downAndUp = Array(repeating: XCUIRemote.Button.down, count: 10) + Array(repeating: .up, count: 10)
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(stock.viewer)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()

        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func expectFocus(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription,
                           file: file, line: line)
        }

        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(control) { remote.press(direction) }
            expectFocus(control, file: file, line: line)
            remote.press(.select)
        }

        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !focused(home) && !focused(libraries) { remote.press(.up) }
        if !focused(libraries) { remote.press(.right) }
        expectFocus(libraries)
        let liveTV = app.navigationBars["Libraries"].buttons
            .matching(NSPredicate(format: "label IN %@", ["tv", "Live TV"])).firstMatch
        if !liveTV.waitForExistence(timeout: 2) { remote.press(.select) }
        select(liveTV, moving: [.down, .up, .left, .left, .left])
        select(app.cells["Recordings"].firstMatch, moving: [.down, .down, .up])
        select(app.cells["All Recordings"].firstMatch, moving: [.down, .up])
        select(app.buttons[stock.title].firstMatch, moving: downAndUp)
        #endif
        defer { app.terminate() }

        let details = app.navigationBars[stock.title]
        let picker = app.navigationBars["Add to Playlist"]
        let add = app.buttons["dvr.recording.playlist"].firstMatch
        let create = app.buttons["library-list.create"].firstMatch
        let name = app.textFields["library-list.name"].firstMatch
        let existing = app.buttons["library-list.item." + stock.existing].firstMatch
        let episodePath = "/LiveTv/Recordings/" + stock.recording

        func press(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            #if os(iOS)
            reveal(control, in: app)
            tap(control)
            #else
            select(control, moving: downAndUp, file: file, line: line)
            #endif
        }

        func openPicker() {
            press(add)
            XCTAssertTrue(picker.waitForExistence(timeout: 8) && name.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(app.staticTexts["library-list.seed-title"].firstMatch.label, stock.title)
            XCTAssertTrue(existing.waitForExistence(timeout: 8) && !create.isEnabled, app.debugDescription)
            XCTAssertFalse(app.buttons["library-list.item." + stock.publicList].exists
                           || app.buttons["library-list.item." + stock.peerList].exists, app.debugDescription)
        }

        func enterName() {
            press(name)
            #if os(tvOS)
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.waitForExistence(timeout: 8), app.debugDescription)
            name.typeText(" " + playlistName + " ")
            remote.press(.menu)
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8), app.debugDescription)
            #else
            name.typeText(" " + playlistName + " ")
            #endif
            XCTAssertTrue(picker.exists && create.isEnabled, app.debugDescription)
        }

        func expectPickerReturn() {
            XCTAssertTrue(picker.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(details.exists, app.debugDescription)
            #if os(tvOS)
            expectFocus(add)
            #endif
        }

        func returnToRow(_ title: String) {
            let bar = app.navigationBars[title]
            #if os(iOS)
            tap(bar.buttons.firstMatch)
            #else
            remote.press(.menu)
            #endif
            XCTAssertTrue(bar.waitForNonExistence(timeout: 8) && recordings.exists, app.debugDescription)
            let row = app.buttons[title].firstMatch
            XCTAssertTrue(row.exists, app.debugDescription)
            #if os(tvOS)
            expectFocus(row)
            #endif
        }

        func expectOtherState(_ current: Receipt) {
            XCTAssertEqual(current.liveStatus, stock.liveStatus)
            XCTAssertEqual(current.liveTimer, stock.liveTimer)
            XCTAssertEqual(current.tunerOpens, stock.tunerOpens)
            XCTAssertTrue(current.existingPreserved && current.playback.isEmpty && current.otherWrites.isEmpty)
        }

        func expectNoCreate(_ current: Receipt) {
            XCTAssertTrue(current.creates.isEmpty)
            XCTAssertNil(current.created)
            expectOtherState(current)
        }

        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["dvr.recording.goToSeries"].exists && app.buttons["dvr.recording.watched"].exists,
                      app.debugDescription)
        openPicker()
        enterName()
        #if os(iOS)
        tap(picker.buttons["Cancel"])
        #else
        remote.press(.menu)
        #endif
        expectPickerReturn()
        expectNoCreate(try await state())

        openPicker()
        enterName()
        let beforeRefusal = try await state("deny-recording")
        press(create)
        let refused = try await observed {
            $0.events.dropFirst(beforeRefusal.events.count).contains {
                $0.path == episodePath && $0.viewer == stock.viewer && $0.authorized && $0.status == 403
            }
        }
        expectNoCreate(refused)
        XCTAssertTrue(picker.exists && create.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)

        let beforeCreate = try await state("withhold-receipt")
        press(create)
        XCTAssertTrue(create.wait(for: \.label, toEqual: "Verify Playlist", timeout: 10), app.debugDescription)
        XCTAssertTrue(picker.exists && !name.isEnabled && !existing.isEnabled, app.debugDescription)
        XCTAssertTrue(create.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        let beforeVerify = try await state()
        let created = try XCTUnwrap(beforeVerify.created)
        let writes = beforeVerify.creates
        XCTAssertEqual(writes.count, 1)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.path, "/Playlists")
        XCTAssertEqual(write.viewer, stock.viewer)
        XCTAssertEqual(write.name, playlistName)
        XCTAssertEqual(write.ids, [stock.recording])
        XCTAssertEqual(write.isPublic, false)
        XCTAssertTrue(write.authorized && (200..<300).contains(write.status))

        let events = Array(beforeVerify.events.dropFirst(beforeCreate.events.count))
        let mutation = try XCTUnwrap(events.firstIndex { $0.method == "POST" })
        let route = "/Playlists/" + created.id
        let viewerItems = "/Users/" + stock.viewer + "/Items/"
        for path in [episodePath, viewerItems + stock.recording, viewerItems + stock.series, viewerItems + stock.season] {
            XCTAssertTrue(events.prefix(mutation).contains {
                $0.path == path && $0.viewer == stock.viewer && $0.authorized && $0.status == 200
            }, "Missing exact authorized DVR seed read for \(path).")
        }
        func orderedMembership(_ event: Receipt.Event, status: Int) -> Bool {
            event.path == route + "/Items" && event.ordered && event.viewer == stock.viewer
                && event.authorized && event.status == status
        }

        XCTAssertTrue(events.dropFirst(mutation + 1).contains { orderedMembership($0, status: 503) })
        press(create)
        expectPickerReturn()
        let after = try await state()
        XCTAssertEqual(after.creates.count, 1)
        let verifyEvents = after.events.dropFirst(beforeVerify.events.count)
        XCTAssertTrue(verifyEvents.contains { orderedMembership($0, status: 200) })
        XCTAssertTrue(verifyEvents.contains { $0.path == route + "/Users" && $0.authorized && $0.status == 200 })
        let final = try XCTUnwrap(after.created)
        XCTAssertEqual(final.id, created.id)
        XCTAssertEqual(final.name, playlistName)
        XCTAssertFalse(final.isPublic)
        XCTAssertTrue(final.ownerAuthorized)
        XCTAssertTrue([403, 404].contains(final.peerStatus))
        XCTAssertEqual(final.members, [.init(id: stock.recording, type: "Episode", series: stock.series, season: stock.season)])
        expectOtherState(after)

        returnToRow(stock.title)
        press(app.buttons[stock.liveTitle].firstMatch)
        XCTAssertTrue(app.navigationBars[stock.liveTitle].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["dvr.recording.play"].exists, app.debugDescription)
        XCTAssertFalse(add.exists, app.debugDescription)
        returnToRow(stock.liveTitle)
        let finalState = try await state()
        XCTAssertEqual(finalState.creates.count, 1)
        expectOtherState(finalState)
    }

    #if os(iOS)
    @MainActor
    func testJellyfinBadgesAndKeepsOnlyTheSelectedRecording() async throws {
        try await exercise(provider: "Jellyfin", variable: "MOONFIN_JELLYFIN_INCOMPLETE_URL",
                           recordingID: "2aa52be63a4348379ae542c659ca0555", otherID: "d8257e14644b4c649c3f7cba40e2ef72")
    }

    @MainActor
    func testEmbyBadgesAndKeepsOnlyTheSelectedRecording() async throws {
        try await exercise(provider: "Emby", variable: "MOONFIN_EMBY_INCOMPLETE_URL", recordingID: "41", otherID: "42")
    }

    @MainActor
    private func exercise(provider: String, variable: String, recordingID: String, otherID: String) async throws {
        guard let address = ProcessInfo.processInfo.environment[variable],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Moonbase recording status fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let addressField = app.textFields["login.address"]
        reveal(addressField, in: app)
        tap(addressField)
        addressField.typeText(address)
        if provider == "Emby" {
            let picker = app.buttons["login.type"]
            reveal(picker, in: app)
            tap(picker)
            tap(app.buttons["Emby"])
        }
        let username = app.textFields["login.username"]
        reveal(username, in: app)
        tap(username)
        username.typeText("viewer")
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))

        tap(app.tabBars.buttons["Libraries"])
        tap(app.buttons["Live TV"])
        tap(app.buttons["Recordings"])
        let first = app.descendants(matching: .any)["dvr.incomplete.badge." + recordingID].firstMatch
        let second = app.descendants(matching: .any)["dvr.incomplete.badge." + otherID].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(second.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "23 of 37 min")).firstMatch.exists)

        tap(app.buttons["dvr.incomplete.options." + recordingID])
        tap(app.buttons["Keep as Complete"])
        tap(app.buttons["Confirm"])
        XCTAssertTrue(first.waitForNonExistence(timeout: 12))
        XCTAssertTrue(second.exists)
        XCTAssertTrue(app.buttons["Partial Fixture Recording"].exists)
        XCTAssertTrue(app.buttons["Complete Fixture Recording"].exists)

        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        let state = try JSONDecoder().decode(FixtureState.self, from: data)
        XCTAssertEqual(state.dismissed, [recordingID])
        XCTAssertGreaterThanOrEqual(state.reads, 2)
    }

    private struct FixtureState: Decodable {
        let dismissed: [String]
        let reads: Int
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 12), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<25 {
            if element.isHittable { return }
            app.swipeUp()
        }
    }
    #endif
}
#endif
