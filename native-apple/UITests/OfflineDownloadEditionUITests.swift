#if os(iOS)
import CoreGraphics
import Foundation
import Vision
import XCTest

final class OfflineDownloadEditionUITests: XCTestCase {
    @MainActor
    func testStockManualEpisodeQueueUsesExactSavedOriginalAndCanStreamTheQueue() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_EDITION_LOCAL_KEY"], let saved = environment["MOONFIN_EDITION_DOWNLOADED_ITEM"],
              let first = environment["MOONFIN_EDITION_SAVED_SIBLING"] else {
            throw XCTSkip("Run with the stock manual episode queue Original fixture.")
        }
        continueAfterFailure = false
        let firstTitle = try XCTUnwrap(environment["MOONFIN_EDITION_TITLE"])
        let savedTitle = try XCTUnwrap(environment["MOONFIN_EDITION_NEXT_TITLE"])
        let unsaved = try XCTUnwrap(environment["MOONFIN_EDITION_SAVED_LATER"])
        let caption = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT"])
        let captionTitle = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT_TITLE"])
        XCTAssertEqual(saved, environment["MOONFIN_EDITION_NEXT_EPISODE"])

        struct Receipt: Decodable {
            struct Event: Decodable {
                let kind: String
                let item: String
                let source: String
                let session: String?
                let method: String?
                let status: Int?
                let ticks: Int64?
            }
            let savedItems: [String]
            let bookmark: Int64?
            let transport: [Event]
        }
        func exchange(_ action: String? = nil) async throws -> Receipt? {
            let path = action.map { "fixture/local-episode/\($0)" } ?? "fixture/local-episode"
            var request = URLRequest(url: url.appending(path: path))
            request.httpMethod = action == nil ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, action == nil ? 200 : 204)
            return action == nil ? try JSONDecoder().decode(Receipt.self, from: data) : nil
        }
        func state(_ name: String, until predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(17)
            repeat {
                let value = try await exchange()
                let receipt = try XCTUnwrap(value)
                if predicate(receipt) { return receipt }
                try await Task.sleep(for: .milliseconds(120))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Receipt?, name)
        }
        func reports(_ receipt: Receipt, since offset: Int = 0) -> [Receipt.Event] {
            Array(receipt.transport.filter { $0.kind != "bookmark" }.dropFirst(offset))
        }
        func contains(_ receipt: Receipt, item: String, kind: String, after offset: Int = 0,
                      status: Int? = nil) -> Bool {
            reports(receipt, since: offset).contains { $0.kind == kind && $0.item == item && (status == nil || $0.status == status) }
        }

        let app = try openEditionViewer(address: address, environment: environment, additionalArguments: [
            "-applyEDL", "YES", "-maximumBitrate", "0", "-resumePlayback", "NO", "-autoplayNextEpisode", "NO"
        ])
        defer { app.terminate() }
        let seeded = try await state("The owner’s exact two saved Originals") { Set($0.savedItems) == [first, saved] }
        XCTAssertEqual(seeded.bookmark, 130_000_000)
        XCTAssertTrue(reports(seeded).isEmpty)
        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText(firstTitle)
        tap(app.buttons["catalog.item.\(first)"].firstMatch, in: app)
        let details = app.buttons["detail.quickLook.fullDetails"].firstMatch
        if details.waitForExistence(timeout: 2) { tap(details, in: app) }
        let play = app.buttons["detail.play"].firstMatch
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60))
        func reveal(_ identifier: String) -> XCUIElement {
            let button = app.buttons[identifier].firstMatch
            if !button.isHittable { picture.tap() }
            XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 6), app.debugDescription)
            return button
        }
        func pause() {
            let transport = app.buttons["Play/Pause"].firstMatch
            if !transport.waitForExistence(timeout: 1) { picture.tap() }
            XCTAssertTrue(transport.waitForExistence(timeout: 5), app.debugDescription)
            let frame = transport.frame
            XCTAssertTrue(app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)))
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }
        func pick(_ item: String) {
            reveal("playback.episodes.open").tap()
            let sheet = app.navigationBars["Episodes"].firstMatch
            XCTAssertTrue(sheet.waitForExistence(timeout: 6), app.debugDescription)
            tap(app.buttons["playback.episodes.item.\(item)"].firstMatch, in: app)
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 6), app.debugDescription)
        }
        func next() {
            reveal("playback.episodeSteps").tap()
            tap(app.buttons["Next"].firstMatch, in: app)
        }
        func close() {
            tap(app.revealPlayerCloseControl(), in: app)
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        }
        func start(_ item: String, after offset: Int, at ticks: Int64? = nil) async throws -> (String, Receipt) {
            let receipt = try await state("The exact online episode starts at its original EDL position") {
                contains($0, item: item, kind: "start", after: offset, status: 204)
            }
            let row = try XCTUnwrap(reports(receipt, since: offset).first { $0.kind == "start" && $0.item == item })
            XCTAssertEqual(row.source, item)
            XCTAssertEqual(row.method, "DirectPlay")
            if let ticks { XCTAssertEqual(row.ticks, ticks) }
            return (try XCTUnwrap(row.session), receipt)
        }
        func heldStop(_ session: String, after offset: Int) async throws -> Receipt {
            let receipt = try await state("The exact original Stop is held before looking at the destination") {
                reports($0, since: offset).contains { $0.kind == "stop-held" && $0.item == first && $0.session == session }
            }
            XCTAssertFalse(reports(receipt, since: offset).contains { $0.item == saved || $0.item == unsaved })
            return receipt
        }
        func verifyFallbackReceipts(_ receipt: Receipt, after offset: Int, from session: String, to target: String) throws {
            let rows = reports(receipt, since: offset)
            let stop = try XCTUnwrap(rows.firstIndex { $0.kind == "stop" && $0.status == 204 && $0.session == session })
            let opened = try XCTUnwrap(rows.firstIndex { $0.kind == "start" && $0.item == target })
            XCTAssertLessThan(stop, opened)
        }

        tap(play, in: app)
        let (firstSession, _) = try await start(first, after: 0, at: 90_000_000)
        pause()
        pick(saved)
        _ = try await heldStop(firstSession, after: 0)
        _ = try await exchange("refuse")
        let issue = app.alerts["Playback Unavailable"].firstMatch
        XCTAssertTrue(issue.waitForExistence(timeout: 8), app.debugDescription)
        issue.buttons["OK"].tap()
        let refused = try await state("Refusal preserves the exact in-player original") {
            contains($0, item: first, kind: "stop", status: 503)
        }
        XCTAssertEqual(refused.bookmark, 130_000_000)
        XCTAssertTrue(reports(refused).allSatisfy { $0.item == first && $0.source == first })
        let afterRefusal = reports(refused).count
        next()
        reveal("playback.timeline.open").tap()
        let elapsed = app.staticTexts["playback.timeline.elapsed"].firstMatch
        XCTAssertTrue(elapsed.waitForExistence(timeout: 6), app.debugDescription)
        let chapterTime = elapsed.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
        XCTAssertEqual(chapterTime, 20)
        tap(app.buttons["Done"].firstMatch, in: app)
        next()
        _ = try await heldStop(firstSession, after: afterRefusal)
        _ = try await exchange("accept")
        let local = try await state("The accepted step checks the exact saved successor's EDL") {
            contains($0, item: saved, kind: "edl", after: afterRefusal, status: 404)
        }
        let localEvents = reports(local, since: afterRefusal)
        let stop = try XCTUnwrap(localEvents.firstIndex { $0.kind == "stop" && $0.session == firstSession })
        let edl = try XCTUnwrap(localEvents.firstIndex { $0.kind == "edl" && $0.item == saved })
        XCTAssertLessThan(stop, edl)
        XCTAssertEqual(localEvents[stop].status, 204)
        XCTAssertEqual(localEvents[stop].ticks, 200_000_000)
        XCTAssertEqual(localEvents[edl].source, saved)
        pause()
        reveal("playback.externalSubtitles").tap()
        let localCaption = app.buttons["playback.captions.primary.external.\(caption)"].firstMatch
        tap(localCaption.exists ? localCaption : app.buttons[captionTitle].firstMatch, in: app)
        let cue = app.staticTexts["playback.subtitleText"].firstMatch
        XCTAssertTrue(cue.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(cue.label, "Caption for \(savedTitle)")
        let photo = app.screenshot()
        let recognition = VNRecognizeTextRequest()
        try VNImageRequestHandler(data: photo.pngRepresentation).perform([recognition])
        let visibleWords = recognition.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ") ?? ""
        XCTAssertTrue(visibleWords.localizedCaseInsensitiveContains("Caption for \(savedTitle)"), visibleWords)
        let localProof = XCTAttachment(screenshot: photo)
        localProof.name = "Exact saved Original selected by manual episode step"
        localProof.lifetime = .keepAlways
        add(localProof)
        pick(unsaved)
        let (unsavedSession, sibling) = try await start(unsaved, after: afterRefusal, at: 0)
        XCTAssertEqual(reports(sibling, since: afterRefusal).filter { $0.item == saved }.map(\.kind), ["edl"])
        XCTAssertTrue((1...90_000_000).contains(try XCTUnwrap(sibling.bookmark)))
        close()
        let afterSibling = try await state("Closing the regularly streamed sibling stops only its own session") {
            contains($0, item: unsaved, kind: "stop", status: 204)
        }
        XCTAssertEqual(reports(afterSibling).last { $0.kind == "stop" }?.session, unsavedSession)

        let serverOffset = reports(afterSibling).count
        play.press(forDuration: 0.8)
        let bypass = app.buttons["detail.playFromServer"].firstMatch
        XCTAssertTrue(bypass.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(bypass.label, "Play Queue from Server")
        bypass.tap()
        let (serverFirst, _) = try await start(first, after: serverOffset, at: 90_000_000)
        pause()
        pick(saved)
        _ = try await heldStop(serverFirst, after: serverOffset)
        _ = try await exchange("accept")
        let (serverSaved, server) = try await start(saved, after: serverOffset)
        try verifyFallbackReceipts(server, after: serverOffset, from: serverFirst, to: saved)
        pause()
        let serverSavedOffset = reports(server).count
        pick(unsaved)
        let (serverSibling, onlineSibling) = try await start(unsaved, after: serverSavedOffset)
        try verifyFallbackReceipts(onlineSibling, after: serverSavedOffset, from: serverSaved, to: unsaved)
        pause()
        let returnOffset = reports(onlineSibling).count
        pick(saved)
        let (serverSavedAgain, returned) = try await start(saved, after: returnOffset)
        try verifyFallbackReceipts(returned, after: returnOffset, from: serverSibling, to: saved)
        close()
        let bypassClosed = try await state("Native Close stops the saved episode after re-entry in the server-only queue") {
            reports($0).contains { $0.kind == "stop" && $0.session == serverSavedAgain && $0.status == 204 }
        }

        _ = try await exchange("edit")
        let editedOffset = reports(bypassClosed).count
        tap(play, in: app)
        let (editedFirst, _) = try await start(first, after: editedOffset, at: 90_000_000)
        pause()
        pick(saved)
        _ = try await heldStop(editedFirst, after: editedOffset)
        _ = try await exchange("accept")
        let (editedSaved, edited) = try await start(saved, after: editedOffset, at: 90_000_000)
        try verifyFallbackReceipts(edited, after: editedOffset, from: editedFirst, to: saved)
        XCTAssertTrue(contains(edited, item: saved, kind: "edl", after: editedOffset, status: 200))
        close()
        let final = try await state("Native Close stops the exact edited server stream") {
            reports($0).contains { $0.kind == "stop" && $0.session == editedSaved && $0.status == 204 }
        }
        XCTAssertEqual(Set(final.savedItems), [first, saved])
        XCTAssertEqual(reports(final).filter { $0.kind == "stop" && $0.status == 204 }.compactMap(\.session),
                       [firstSession, unsavedSession, serverFirst, serverSaved, serverSibling, serverSavedAgain, editedFirst, editedSaved])
    }

    // A pinned terminal auto-advance moves one occurrence before resolving a local Original.
    @MainActor
    func testStockTerminalNextUpSelectsTheExactSavedOriginalAfterStop() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_EDITION_LOCAL_KEY"], let saved = environment["MOONFIN_EDITION_DOWNLOADED_ITEM"] else {
            throw XCTSkip("Run with the disposable stock terminal Next Up fixture.")
        }
        continueAfterFailure = false
        let first = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let firstTitle = try XCTUnwrap(environment["MOONFIN_EDITION_TITLE"])
        let nextTitle = try XCTUnwrap(environment["MOONFIN_EDITION_NEXT_TITLE"])
        let later = try XCTUnwrap(environment["MOONFIN_EDITION_SAVED_LATER"])
        let laterTitle = try XCTUnwrap(environment["MOONFIN_EDITION_SAVED_LATER_TITLE"])
        let caption = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT"])
        let captionTitle = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT_TITLE"])
        XCTAssertEqual(saved, environment["MOONFIN_EDITION_NEXT_EPISODE"])

        struct Receipt: Decodable {
            struct Event: Decodable {
                let kind: String
                let item: String
                let source: String
                let session: String?
                let method: String?
                let status: Int?
                let ticks: Int64?
            }
            let savedItems: [String]
            let bookmark: Int64?
            let completed: Bool
            let transport: [Event]
        }
        func request(_ action: String? = nil) async throws -> (Data, Int?) {
            let path = action.map { "fixture/local-episode/\($0)" } ?? "fixture/local-episode"
            var request = URLRequest(url: url.appending(path: path))
            request.httpMethod = action == nil ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode)
        }
        func state(timeout: Duration = .seconds(14), until predicate: (Receipt) -> Bool = { _ in true }) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            repeat {
                let (data, status) = try await request()
                XCTAssertEqual(status, 200)
                let receipt = try JSONDecoder().decode(Receipt.self, from: data)
                if predicate(receipt) { return receipt }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Receipt?, "The exact terminal Next Up receipt did not arrive.")
        }
        func exactEvents(_ receipt: Receipt, after count: Int) -> [Receipt.Event] {
            Array(receipt.transport.filter { $0.kind != "bookmark" }.dropFirst(count))
        }

        let app = try openEditionViewer(address: address, environment: environment, additionalArguments: [
            "-applyEDL", "YES", "-maximumBitrate", "0", "-autoplayNextEpisode", "YES",
            "-playback.nextUpDisplay", "extended", "-playback.nextUpTimeout", "3000"
        ])
        defer { app.terminate() }
        let seeded = try await state()
        XCTAssertTrue(exactEvents(seeded, after: 0).isEmpty)
        XCTAssertEqual(Set(seeded.savedItems), [saved, later])
        XCTAssertEqual(seeded.bookmark, 130_000_000)

        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText(firstTitle)
        tap(app.buttons["catalog.item.\(first)"].firstMatch, in: app)
        let fullDetails = app.buttons["detail.quickLook.fullDetails"].firstMatch
        if fullDetails.waitForExistence(timeout: 2) { tap(fullDetails, in: app) }
        let play = app.buttons["detail.play"].firstMatch
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60))
        func reveal(_ control: XCUIElement) {
            if !control.isHittable { picture.tap() }
            tap(control, in: app)
        }
        func closePlayer() {
            tap(app.revealPlayerCloseControl(), in: app)
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        }
        func playPredecessor(after count: Int) async throws -> Receipt.Event {
            tap(play, in: app)
            let held = try await state(timeout: .seconds(45)) {
                exactEvents($0, after: count).contains { $0.kind == "stop-held" && $0.item == first }
            }
            let phase = exactEvents(held, after: count)
            let started = try XCTUnwrap(phase.first { $0.kind == "start" })
            let stopped = try XCTUnwrap(phase.first { $0.kind == "stop-held" })
            XCTAssertEqual(phase.filter { ["negotiate", "start", "stop-held"].contains($0.kind) }.map(\.kind),
                           ["negotiate", "start", "stop-held"])
            XCTAssertTrue(phase.allSatisfy { $0.item == first && $0.source == first })
            XCTAssertEqual(started.session, stopped.session)
            XCTAssertNotNil(started.session)
            XCTAssertEqual(started.status, 204)
            XCTAssertEqual(started.method, "DirectPlay")
            XCTAssertEqual(stopped.method, "DirectPlay")
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(stopped.ticks), 230_000_000)
            XCTAssertTrue(app.staticTexts[nextTitle].exists, app.debugDescription)
            XCTAssertFalse(app.staticTexts[laterTitle].exists)
            return stopped
        }

        let refusedPredecessor = try await playPredecessor(after: 0)
        let (_, refusalStatus) = try await request("refuse")
        XCTAssertEqual(refusalStatus, 204)
        let failure = app.alerts["Playback Unavailable"]
        XCTAssertTrue(failure.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(failure.staticTexts["Jellyfin couldn’t confirm that the previous episode stopped."].exists)
        tap(failure.buttons["Close Player"].firstMatch, in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await state()
        let refusedEvents = exactEvents(refused, after: 0)
        XCTAssertEqual(refusedEvents.filter { $0.kind == "stop" }.map(\.status), [503])
        XCTAssertEqual(refusedEvents.last?.session, refusedPredecessor.session)
        XCTAssertTrue(refusedEvents.allSatisfy { $0.item == first })
        XCTAssertEqual(refused.bookmark, 130_000_000)
        XCTAssertFalse(refused.completed)

        let localOffset = refusedEvents.count
        let acceptedPredecessor = try await playPredecessor(after: localOffset)
        let (_, acceptStatus) = try await request("accept")
        XCTAssertEqual(acceptStatus, 204)
        let opened = try await state { receipt in
            exactEvents(receipt, after: localOffset).contains { $0.kind == "edl" && $0.item == saved }
        }
        let opening = exactEvents(opened, after: localOffset)
        XCTAssertEqual(opening.filter { $0.kind == "stop" }.map(\.session), [acceptedPredecessor.session])
        XCTAssertEqual(opening.filter { $0.kind == "stop" }.map(\.status), [204])
        XCTAssertEqual(opening.last?.kind, "edl")
        XCTAssertEqual(opening.last?.source, saved)
        XCTAssertEqual(opening.last?.status, 404)

        let nativeTransport = app.buttons["Play/Pause"].firstMatch
        if !nativeTransport.waitForExistence(timeout: 1) { picture.tap() }
        XCTAssertTrue(nativeTransport.waitForExistence(timeout: 5), app.debugDescription)
        let frame = nativeTransport.frame
        let viewport = app.frame
        XCTAssertTrue(!frame.isEmpty && viewport.contains(CGPoint(x: frame.midX, y: frame.midY)))
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - viewport.minX, dy: frame.midY - viewport.minY)).tap()
        reveal(app.buttons["playback.timeline.open"].firstMatch)
        let elapsed = app.staticTexts["playback.timeline.elapsed"].firstMatch
        XCTAssertTrue(elapsed.waitForExistence(timeout: 6), app.debugDescription)
        let seconds = elapsed.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
        XCTAssertTrue((0...8).contains(seconds), "Terminal Next Up starts at zero despite the saved 13-second bookmark: \(elapsed.label)")
        tap(app.buttons["Done"].firstMatch, in: app)
        reveal(app.buttons["playback.externalSubtitles"].firstMatch)
        let localCaption = app.buttons["playback.captions.primary.external.\(caption)"].firstMatch
        tap(localCaption.exists ? localCaption : app.buttons[captionTitle].firstMatch, in: app)
        let visibleCue = app.staticTexts["playback.subtitleText"].firstMatch
        XCTAssertTrue(visibleCue.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(visibleCue.label, "Caption for \(nextTitle)")
        let cue = XCTAttachment(screenshot: app.screenshot())
        cue.name = "Terminal Next Up opens the exact saved Episode and its own subtitle"
        cue.lifetime = .keepAlways
        add(cue)
        closePlayer()
        let closedLocal = try await state { receipt in
            guard let bookmark = receipt.bookmark else { return false }
            return bookmark > 0 && bookmark < 90_000_000
        }
        let localPhase = exactEvents(closedLocal, after: localOffset)
        XCTAssertEqual(localPhase.filter { $0.item == saved }.map(\.kind), ["edl"])
        XCTAssertEqual(localPhase.filter { $0.kind == "stop" }.map(\.status), [204])
        XCTAssertFalse(localPhase.contains { $0.item == later })
        XCTAssertEqual(Set(closedLocal.savedItems), [saved, later])
        XCTAssertFalse(closedLocal.completed)

        let (_, editStatus) = try await request("edit")
        XCTAssertEqual(editStatus, 204)
        let editedOffset = localOffset + localPhase.count
        let editedPredecessor = try await playPredecessor(after: editedOffset)
        let (_, editedAcceptStatus) = try await request("accept")
        XCTAssertEqual(editedAcceptStatus, 204)
        let online = try await state { receipt in
            exactEvents(receipt, after: editedOffset).contains { $0.kind == "start" && $0.item == saved }
                && exactEvents(receipt, after: editedOffset).contains { $0.kind == "media" && $0.item == saved && $0.status == 206 }
        }
        let serverPhase = exactEvents(online, after: editedOffset)
        let start = try XCTUnwrap(serverPhase.first { $0.item == saved && $0.kind == "start" })
        let session = try XCTUnwrap(start.session)
        XCTAssertNotEqual(session, editedPredecessor.session)
        XCTAssertEqual(start.source, saved)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.status, 204)
        XCTAssertEqual(start.ticks, 90_000_000)
        let oldStop = try XCTUnwrap(serverPhase.firstIndex { $0.kind == "stop" && $0.session == editedPredecessor.session })
        let newLookup = try XCTUnwrap(serverPhase.firstIndex { $0.kind == "edl" && $0.item == saved && $0.status == 200 })
        XCTAssertLessThan(oldStop, newLookup)
        closePlayer()
        let final = try await state { $0.transport.contains { $0.kind == "stop" && $0.session == session } }
        let finalEvents = exactEvents(final, after: editedOffset)
        XCTAssertEqual(finalEvents.filter { $0.kind == "stop" }.map(\.session), [editedPredecessor.session, session])
        XCTAssertEqual(finalEvents.filter { $0.kind == "stop" }.map(\.status), [204, 204])
        XCTAssertFalse(finalEvents.contains { $0.item == later })
        XCTAssertEqual(Set(final.savedItems), [saved, later])
    }

    @MainActor
    func testStockEarlyCreditsNextUpUsesTheExactSavedOriginal() async throws {
        struct Credits: Decodable {
            let end: Int64
            let duration: Int64
            let predecessorCaption: String
        }
        struct Receipt: Decodable {
            struct Event: Decodable {
                let kind: String
                let item: String
                let source: String
                let session: String?
                let method: String?
                let status: Int?
                let ticks: Int64?
                let paused: Bool?
                let subtitleIndex: Int?
            }
            let savedItems: [String]
            let bookmark: Int64?
            let completed: Bool
            let transport: [Event]
        }

        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_EDITION_LOCAL_KEY"],
              let creditsData = environment["MOONFIN_EDITION_CREDITS"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the disposable stock iPhone Credits Next Up Original fixture.")
        }
        let credits = try JSONDecoder().decode(Credits.self, from: creditsData)
        let first = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let firstTitle = try XCTUnwrap(environment["MOONFIN_EDITION_TITLE"])
        let saved = try XCTUnwrap(environment["MOONFIN_EDITION_DOWNLOADED_ITEM"])
        let nextTitle = try XCTUnwrap(environment["MOONFIN_EDITION_NEXT_TITLE"])
        let later = try XCTUnwrap(environment["MOONFIN_EDITION_SAVED_LATER"])
        let laterTitle = try XCTUnwrap(environment["MOONFIN_EDITION_SAVED_LATER_TITLE"])
        let caption = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT"].flatMap(Int.init))
        let captionTitle = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT_TITLE"])
        XCTAssertEqual(saved, environment["MOONFIN_EDITION_NEXT_EPISODE"])
        XCTAssertEqual(credits.end, 360_000_000)
        XCTAssertEqual(credits.duration, 650_000_000)

        continueAfterFailure = false
        func request(_ action: String? = nil) async throws -> Data {
            let path = action.map { "fixture/local-episode/\($0)" } ?? "fixture/local-episode"
            var request = URLRequest(url: url.appending(path: path))
            request.httpMethod = action == nil ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, action == nil ? 200 : 204)
            return data
        }
        func state(_ message: String = "", until predicate: (Receipt) -> Bool = { _ in true }) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(24)
            repeat {
                let receipt = try JSONDecoder().decode(Receipt.self, from: await request())
                if predicate(receipt) { return receipt }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Receipt?, message)
        }
        func events(_ receipt: Receipt, after count: Int = 0) -> [Receipt.Event] {
            Array(receipt.transport.filter { $0.kind != "bookmark" }.dropFirst(count))
        }

        let app = try openEditionViewer(address: address, environment: environment, additionalArguments: [
            "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0",
            "-autoplayNextEpisode", "YES", "-playback.nextUpDisplay", "extended", "-playback.nextUpTimeout", "12000",
            "-replace_skip_outro_with_next_up", "YES", "-siloMediaSegmentActions", "intro:askToSkip,outro:skip"
        ])
        defer { app.terminate() }
        let seeded = try await state()
        XCTAssertEqual(Set(seeded.savedItems), [first, saved])
        let seedReads = events(seeded)
        XCTAssertEqual(seedReads.count, 2)
        XCTAssertEqual(Set(seedReads.map(\.item)), [first, saved])
        XCTAssertTrue(seedReads.allSatisfy {
            $0.kind == "subtitle" && $0.item == $0.source && $0.status == 200 && $0.subtitleIndex == caption
        })
        XCTAssertEqual(seeded.bookmark, 130_000_000)

        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText(firstTitle)
        tap(app.buttons["catalog.item.\(first)"].firstMatch, in: app)
        let fullDetails = app.buttons["detail.quickLook.fullDetails"].firstMatch
        if fullDetails.waitForExistence(timeout: 2) { tap(fullDetails, in: app) }

        let play = app.buttons["detail.play"].firstMatch
        let next = app.buttons["playback.next-up.play"].firstMatch
        let countdown = app.descendants(matching: .any)["playback.next-up.countdown"].firstMatch
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60))
        func reveal(_ control: XCUIElement) {
            if !control.isHittable { picture.tap() }
            tap(control, in: app)
        }
        func closePlayer() {
            tap(app.revealPlayerCloseControl(), in: app)
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        }
        func beginPredecessor(forceServer: Bool) {
            for _ in 0..<5 where !play.isHittable { app.swipeDown() }
            if forceServer {
                XCTAssertTrue(play.isHittable, app.debugDescription)
                play.press(forDuration: 0.8)
                let bypass = app.buttons["detail.playFromServer"].firstMatch
                XCTAssertTrue(bypass.waitForExistence(timeout: 6))
                XCTAssertEqual(bypass.label, "Play Queue from Server")
                tap(bypass, in: app)
            } else {
                tap(play, in: app)
            }
        }
        func finishEarlyCredits(after count: Int, allowsCountdown: Bool = false, forceServer: Bool = false) async throws -> Receipt.Event {
            beginPredecessor(forceServer: forceServer)
            let offered = try await state("The stock original must land on its playable post-Credits tail.") {
                let phase = events($0, after: count)
                return phase.contains { $0.kind == "progress" && $0.item == first && $0.ticks == credits.end && $0.status == 204 }
                    && phase.contains { $0.kind == "segments" && $0.item == first && $0.status == 200 }
            }
            let beforeStop = events(offered, after: count)
            let started = try XCTUnwrap(beforeStop.first { $0.kind == "start" })
            let session = try XCTUnwrap(started.session)
            XCTAssertEqual(started.item, first)
            XCTAssertEqual(started.source, first)
            XCTAssertEqual(started.method, "DirectPlay")
            XCTAssertEqual(started.ticks, 60_000_000)
            XCTAssertEqual(started.status, 204)
            XCTAssertFalse(beforeStop.contains { $0.item == saved || $0.kind.hasPrefix("stop") })
            let openingEDL = events(offered).filter { $0.kind == "edl" && $0.item == first && $0.source == first }
            XCTAssertEqual(openingEDL.first?.status, 200)
            XCTAssertTrue(beforeStop.contains {
                $0.kind == "edl" && $0.item == first && $0.source == first && ($0.status == 200 || $0.status == 304)
            })
            XCTAssertTrue(next.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(next.label.contains(nextTitle), next.label)
            XCTAssertFalse(app.staticTexts[laterTitle].exists)
            if allowsCountdown {
                XCTAssertTrue(countdown.exists, app.debugDescription)
                let capture = XCTAttachment(screenshot: app.screenshot())
                capture.name = "Credits countdown for the immediate exact saved Episode"
                capture.lifetime = .keepAlways
                add(capture)
            } else {
                tap(next, in: app)
            }
            let held = try await state("The exact predecessor Stop must be held before any successor access.") {
                events($0, after: count).contains { $0.kind == "stop-held" && $0.session == session }
            }
            let phase = events(held, after: count)
            let pending = try XCTUnwrap(phase.first { $0.kind == "stop-held" })
            XCTAssertEqual(phase.filter { ["negotiate", "start", "stop-held"].contains($0.kind) }.map(\.kind),
                           ["negotiate", "start", "stop-held"])
            XCTAssertEqual(pending.source, first)
            XCTAssertEqual(pending.ticks, credits.duration)
            XCTAssertEqual(pending.method, "DirectPlay")
            XCTAssertEqual(pending.session, session)
            XCTAssertTrue(phase.allSatisfy { $0.item == first })
            return pending
        }
        func pauseLocalAndVerifyCue() throws {
            let native = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause")).firstMatch
            if !native.isHittable { picture.tap() }
            XCTAssertTrue(native.waitForExistence(timeout: 6), app.debugDescription)
            let frame = native.frame
            let viewport = app.frame
            XCTAssertTrue(viewport.contains(CGPoint(x: frame.midX, y: frame.midY)))
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - viewport.minX, dy: frame.midY - viewport.minY)).tap()
            reveal(app.buttons["playback.timeline.open"].firstMatch)
            let elapsed = app.staticTexts["playback.timeline.elapsed"].firstMatch
            XCTAssertTrue(elapsed.waitForExistence(timeout: 6), app.debugDescription)
            let seconds = elapsed.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
            XCTAssertTrue((0...8).contains(seconds), "Credits Next Up should start the saved Original at zero: \(elapsed.label)")
            tap(app.buttons["Done"].firstMatch, in: app)
            reveal(app.buttons["playback.externalSubtitles"].firstMatch)
            let localCaption = app.buttons["playback.captions.primary.external.\(caption)"].firstMatch
            tap(localCaption.exists ? localCaption : app.buttons[captionTitle].firstMatch, in: app)
            let cue = app.staticTexts["playback.subtitleText"].firstMatch
            XCTAssertTrue(cue.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(cue.label, "Caption for \(nextTitle)")
            let photo = app.screenshot()
            let recognition = VNRecognizeTextRequest()
            try VNImageRequestHandler(data: photo.pngRepresentation).perform([recognition])
            let words = recognition.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ") ?? ""
            XCTAssertTrue(words.localizedCaseInsensitiveContains("Caption for \(nextTitle)"), words)
            let evidence = XCTAttachment(screenshot: photo)
            evidence.name = "The saved Credits successor displays its exact Original caption"
            evidence.lifetime = .keepAlways
            add(evidence)
        }

        let refused = try await finishEarlyCredits(after: seedReads.count)
        _ = try await request("refuse")
        let failure = app.alerts["Playback Unavailable"]
        XCTAssertTrue(failure.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(failure.staticTexts["Jellyfin couldn’t confirm that the previous episode stopped."].exists)
        tap(failure.buttons["Close Player"].firstMatch, in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        let expectedRefusal = try await state()
        var previous = events(expectedRefusal).count
        let refusedPhase = events(expectedRefusal, after: seedReads.count)
        XCTAssertEqual(refusedPhase.filter { $0.kind == "stop" }.map(\.status), [503])
        XCTAssertEqual(refusedPhase.last?.session, refused.session)
        XCTAssertTrue(refusedPhase.allSatisfy { $0.item == first })
        XCTAssertEqual(expectedRefusal.bookmark, 130_000_000)
        XCTAssertFalse(expectedRefusal.completed)

        for usesCountdown in [false, true] {
            let held = try await finishEarlyCredits(after: previous, allowsCountdown: usesCountdown)
            _ = try await request("accept")
            let opened = try await state("An accepted early Next Up must check the exact saved Original's EDL.") {
                events($0, after: previous).contains { $0.kind == "edl" && $0.item == saved && $0.status == 404 }
            }
            let phase = events(opened, after: previous)
            let accepted = try XCTUnwrap(phase.firstIndex { $0.kind == "stop" && $0.session == held.session })
            let checked = try XCTUnwrap(phase.firstIndex { $0.kind == "edl" && $0.item == saved })
            XCTAssertLessThan(accepted, checked)
            XCTAssertEqual(phase[accepted].status, 204)
            XCTAssertEqual(phase[checked].source, saved)
            try pauseLocalAndVerifyCue()
            closePlayer()
            let closed = try await state("The exact local Original saves a new near-zero bookmark.") {
                guard let bookmark = $0.bookmark else { return false }
                return bookmark > 0 && bookmark < 90_000_000
            }
            let localPhase = events(closed, after: previous)
            XCTAssertEqual(localPhase.filter { $0.item == saved }.map(\.kind), ["edl"])
            XCTAssertEqual(localPhase.filter { $0.kind == "stop" }.map(\.status), [204])
            XCTAssertFalse(localPhase.contains { $0.item == later })
            XCTAssertEqual(Set(closed.savedItems), [first, saved])
            XCTAssertFalse(closed.completed)
            previous = events(closed).count
        }

        func verifyStreamedSuccessor(after count: Int, from original: Receipt.Event, ticks: Int64,
                                     needsExactCaption: Bool = false) async throws -> Receipt {
            let started = try await state("The existing server fallback must play the authorized immediate Episode.") {
                let phase = events($0, after: count)
                return phase.contains { $0.kind == "start" && $0.item == saved && $0.status == 204 }
                    && phase.contains { $0.kind == "media" && $0.item == saved && $0.status == 206 }
                    && (!needsExactCaption || phase.contains { $0.kind == "subtitle" && $0.item == saved && $0.status == 200 })
            }
            let phase = events(started, after: count)
            let start = try XCTUnwrap(phase.first { $0.kind == "start" && $0.item == saved })
            let session = try XCTUnwrap(start.session)
            XCTAssertNotEqual(session, original.session)
            XCTAssertEqual(start.source, saved)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.ticks, ticks)
            let oldStop = try XCTUnwrap(phase.firstIndex { $0.kind == "stop" && $0.session == original.session && $0.status == 204 })
            let firstSuccessor = try XCTUnwrap(phase.firstIndex { $0.item == saved })
            XCTAssertLessThan(oldStop, firstSuccessor)
            if needsExactCaption {
                let subtitle = try XCTUnwrap(phase.first { $0.kind == "subtitle" && $0.item == saved })
                XCTAssertEqual(subtitle.source, saved)
                XCTAssertEqual(subtitle.subtitleIndex, caption)
                let visible = app.staticTexts["playback.subtitleText"].firstMatch
                XCTAssertTrue(visible.waitForExistence(timeout: 6))
                XCTAssertEqual(visible.label, "Caption for \(nextTitle)")
            }
            closePlayer()
            let finished = try await state("Close must stop only the currently streamed successor.") {
                $0.transport.contains { $0.kind == "stop" && $0.session == session && $0.status == 204 }
            }
            let entirePhase = events(finished, after: count)
            XCTAssertEqual(entirePhase.filter { $0.kind == "stop" }.compactMap(\.session),
                           [try XCTUnwrap(original.session), session])
            XCTAssertFalse(entirePhase.contains { $0.item == later })
            return finished
        }

        let override = try await finishEarlyCredits(after: previous, forceServer: true)
        _ = try await request("accept")
        let keptServer = try await verifyStreamedSuccessor(after: previous, from: override, ticks: 0)
        previous = events(keptServer).count

        _ = try await request("edit")
        let edited = try await finishEarlyCredits(after: previous)
        _ = try await request("accept")
        let followedEdit = try await verifyStreamedSuccessor(after: previous, from: edited, ticks: 90_000_000)
        let edits = events(followedEdit, after: previous).filter { $0.item == saved && $0.kind == "edl" }
        XCTAssertTrue(edits.contains { $0.source == saved && $0.status == 200 })
        XCTAssertEqual(Set(followedEdit.savedItems), [first, saved])
        previous = events(followedEdit).count
        _ = try await request("clear-edit")

        let detailsSubtitles = app.buttons["detail.subtitles"].firstMatch
        for _ in 0..<5 where !detailsSubtitles.isHittable { app.swipeUp() }
        tap(detailsSubtitles, in: app)
        let picker = app.navigationBars["Subtitle Track"]
        XCTAssertTrue(picker.waitForExistence(timeout: 6))
        tap(app.buttons[credits.predecessorCaption].firstMatch, in: app)
        XCTAssertTrue(picker.waitForNonExistence(timeout: 6))
        XCTAssertEqual(detailsSubtitles.value as? String, credits.predecessorCaption)
        let explicit = try await finishEarlyCredits(after: previous)
        _ = try await request("accept")
        let keptTrack = try await verifyStreamedSuccessor(after: previous, from: explicit, ticks: 0, needsExactCaption: true)
        XCTAssertEqual(Set(keptTrack.savedItems), [first, saved])
    }

    @MainActor
    func testStockHomeActivityOpensExactSavedOriginals() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_EDITION_HOME_ACTIVITY"] == "1", let address = environment["MOONFIN_EDITION_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1", let key = environment["MOONFIN_EDITION_LOCAL_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Home activity Original fixture.")
        }
        continueAfterFailure = false
        let first = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let firstTitle = try XCTUnwrap(environment["MOONFIN_EDITION_TITLE"])
        let next = try XCTUnwrap(environment["MOONFIN_EDITION_NEXT_EPISODE"])
        let nextTitle = try XCTUnwrap(environment["MOONFIN_EDITION_NEXT_TITLE"])
        let unsaved = try XCTUnwrap(environment["MOONFIN_EDITION_SAVED_LATER"])
        let unsavedTitle = try XCTUnwrap(environment["MOONFIN_EDITION_SAVED_LATER_TITLE"])
        let caption = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT"])
        let captionTitle = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT_TITLE"])
        struct Receipt: Decodable {
            struct Event: Decodable {
                let kind: String
                let item: String
                let source: String
                let session: String?
                let method: String?
                let ticks: Int64?
                let status: Int?
                let authorized: Bool?
            }
            let transport: [Event]
            let savedItems: [String]
            let bookmark: Int64?
            var playback: [Event] { transport.filter { ["edl", "edl-held", "negotiate", "media", "start", "stop"].contains($0.kind) } }
        }
        func request(_ path: String, method: String = "POST") async throws -> (Data, Int?) {
            var request = URLRequest(url: url.appending(path: "fixture/" + path))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            request.httpMethod = method
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode)
        }
        func action(_ path: String) async throws {
            let (_, status) = try await request(path)
            XCTAssertEqual(status, 204)
        }
        func state(_ ready: (Receipt) -> Bool = { _ in true }) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            repeat {
                let (data, status) = try await request("local-episode", method: "GET")
                XCTAssertEqual(status, 200)
                let receipt = try JSONDecoder().decode(Receipt.self, from: data)
                if ready(receipt) { return receipt }
                try await Task.sleep(for: .milliseconds(140))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Receipt?, "The exact stock Home Original receipt did not arrive.")
        }
        func events(_ receipt: Receipt, after count: Int) -> [Receipt.Event] {
            Array(receipt.playback.dropFirst(count))
        }

        let app = try openEditionViewer(address: address, environment: environment, additionalArguments: [
            "-applyEDL", "YES", "-maximumBitrate", "0", "-autoplayNextEpisode", "YES",
            "-playback.nextUpDisplay", "extended", "-playback.nextUpTimeout", "20000"
        ])
        defer { app.terminate() }
        let resumeShelf = app.staticTexts["catalog.shelf.heading.builtin:resume"].firstMatch
        let nextShelf = app.staticTexts["catalog.shelf.heading.builtin:next"].firstMatch
        let firstCard = app.buttons["catalog.item.\(first)"].firstMatch
        let nextCard = app.buttons["catalog.item.\(next)"].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        let back = app.navigationBars["Details"].buttons["BackButton"].firstMatch
        let player = app.otherElements["playback-screen"].firstMatch
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60))
        let allowedReturn = app.navigationBars["Home"].firstMatch

        func returnHome() {
            tap(back, in: app)
            XCTAssertTrue(allowedReturn.waitForExistence(timeout: 8), app.debugDescription)
        }
        func openFirstFromMenu() {
            for _ in 0..<5 where !firstCard.isHittable { app.swipeUp() }
            XCTAssertTrue(firstCard.isHittable, app.debugDescription)
            firstCard.press(forDuration: 0.85)
            tap(app.buttons["home.activity.play"].firstMatch, in: app)
        }
        func playerControl(_ control: XCUIElement) {
            if !control.isHittable { picture.tap() }
            tap(control, in: app)
        }
        func toggleTransport() {
            let native = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause")).firstMatch
            if !native.isHittable { picture.tap() }
            XCTAssertTrue(native.waitForExistence(timeout: 6), app.debugDescription)
            let frame = native.frame
            let viewport = app.frame
            XCTAssertTrue(!frame.isEmpty && viewport.contains(CGPoint(x: frame.midX, y: frame.midY)))
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - viewport.minX, dy: frame.midY - viewport.minY)).tap()
        }
        func verifyLocal(_ title: String, seconds allowed: ClosedRange<Int>, named evidence: String) throws {
            toggleTransport()
            playerControl(app.buttons["playback.timeline.open"].firstMatch)
            let elapsed = app.staticTexts["playback.timeline.elapsed"].firstMatch
            XCTAssertTrue(elapsed.waitForExistence(timeout: 6), app.debugDescription)
            let seconds = elapsed.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
            XCTAssertTrue(allowed.contains(seconds), "The saved Original is at source \(elapsed.label).")
            tap(app.buttons["Done"].firstMatch, in: app)
            playerControl(app.buttons["playback.externalSubtitles"].firstMatch)
            let track = app.buttons["playback.captions.primary.external.\(caption)"].firstMatch
            tap(track.exists ? track : app.buttons[captionTitle].firstMatch, in: app)
            let cue = app.staticTexts["playback.subtitleText"].firstMatch
            XCTAssertTrue(cue.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(cue.label, "Caption for \(title)")
            let screenshot = app.screenshot()
            let recognition = VNRecognizeTextRequest()
            try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
            let text = recognition.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ") ?? ""
            XCTAssertTrue(text.localizedCaseInsensitiveContains("Caption for \(title)"), text)
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = evidence
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func closeToDetails() {
            tap(app.revealPlayerCloseControl(), in: app)
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        }
        func verifyLocalLookup(after offset: Int, item: String) async throws {
            let opened = try await state { $0.playback.dropFirst(offset).contains { $0.kind == "edl" && $0.item == item } }
            let phase = events(opened, after: offset)
            XCTAssertEqual(phase.map(\.kind), ["edl"])
            XCTAssertEqual(phase.first?.item, item)
            XCTAssertEqual(phase.first?.source, item)
            XCTAssertEqual(phase.first?.status, 404)
        }
        func acceptOnline(_ item: String, ticks: Int64, after offset: Int) async throws -> String {
            let playing = try await state { result in
                let phase = events(result, after: offset)
                return phase.contains { $0.kind == "start" && $0.item == item }
                    && phase.contains { $0.kind == "media" && $0.item == item && $0.status == 206 }
            }
            let started = try XCTUnwrap(events(playing, after: offset).first { $0.kind == "start" })
            XCTAssertEqual(started.item, item)
            XCTAssertEqual(started.source, item)
            XCTAssertEqual(started.ticks, ticks)
            XCTAssertEqual(started.method, "DirectPlay")
            XCTAssertEqual(started.status, 204)
            return try XCTUnwrap(started.session)
        }

        let seeded = try await state()
        XCTAssertEqual(Set(seeded.savedItems), [first, next])
        XCTAssertEqual(seeded.bookmark, 130_000_000)
        XCTAssertTrue(resumeShelf.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(firstCard.waitForExistence(timeout: 10), app.debugDescription)
        tap(firstCard, in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(player.exists)
        let detailsOnly = try await state()
        XCTAssertTrue(detailsOnly.playback.isEmpty)
        returnHome()

        try await action("local-first/hold")
        openFirstFromMenu()
        let held = try await state { $0.playback.contains { $0.kind == "edl-held" } }
        XCTAssertEqual(held.playback.map(\.kind), ["edl-held"])
        XCTAssertEqual(held.playback.first?.item, first)
        XCTAssertEqual(held.playback.first?.source, first)
        returnHome()
        try await action("local-first/release")
        let departed = try await state { $0.playback.contains { $0.kind == "edl" && $0.status == 404 } }
        XCTAssertTrue(departed.playback.allSatisfy { $0.item == first && $0.source == first })
        XCTAssertEqual(departed.playback.map(\.kind), ["edl-held", "edl"])
        XCTAssertFalse(player.exists)
        XCTAssertTrue(allowedReturn.exists)

        let resumeOffset = departed.playback.count
        openFirstFromMenu()
        XCTAssertTrue(player.waitForExistence(timeout: 10), app.debugDescription)
        try verifyLocal(firstTitle, seconds: 13...20, named: "Continue Watching plays the exact saved Original from its bookmark")
        try await verifyLocalLookup(after: resumeOffset, item: first)
        closeToDetails()
        returnHome()

        try await action("local-episode/edit")
        let editedOffset = try await state().playback.count
        openFirstFromMenu()
        let streamed = try await acceptOnline(first, ticks: 240_000_000, after: editedOffset)
        closeToDetails()
        let edited = try await state { $0.playback.contains { $0.kind == "stop" && $0.session == streamed } }
        XCTAssertTrue(events(edited, after: editedOffset).contains { $0.kind == "edl" && $0.item == first && $0.source == first && $0.status == 200 })
        XCTAssertEqual(events(edited, after: editedOffset).filter { $0.kind == "stop" }.map(\.status), [204])
        returnHome()
        try await action("local-episode/clear-edit")
        try await action("local-episode/home-next")

        let options = app.buttons["home.options"].firstMatch
        for _ in 0..<5 where !options.isHittable { app.swipeDown() }
        tap(options, in: app)
        tap(app.buttons["Edit Home"].firstMatch, in: app)
        let defaultAction = app.descendants(matching: .any)["home.activity.default-action"].firstMatch
        tap(defaultAction, in: app)
        tap(app.buttons["Play immediately"].firstMatch, in: app)
        tap(app.buttons["Done"].firstMatch, in: app)
        app.swipeDown(velocity: .fast)
        for _ in 0..<8 where !nextCard.isHittable { app.swipeUp() }
        XCTAssertTrue(nextShelf.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(nextCard.waitForExistence(timeout: 8), app.debugDescription)
        let nextOffset = try await state().playback.count
        tap(nextCard, in: app)
        XCTAssertTrue(player.waitForExistence(timeout: 10), app.debugDescription)
        try verifyLocal(nextTitle, seconds: 0...8, named: "Next Up immediately plays the exact saved Original from zero")
        try await verifyLocalLookup(after: nextOffset, item: next)
        toggleTransport()
        let nextUp = app.buttons["playback.next-up.play"].firstMatch
        XCTAssertTrue(nextUp.waitForExistence(timeout: 55), app.debugDescription)
        XCTAssertTrue(nextUp.label.contains(unsavedTitle) || app.staticTexts[unsavedTitle].exists, app.debugDescription)
        tap(nextUp, in: app)
        let successor = try await acceptOnline(unsaved, ticks: 0, after: nextOffset)
        closeToDetails()
        let final = try await state { $0.playback.contains { $0.kind == "stop" && $0.session == successor && $0.status == 204 } }
        XCTAssertEqual(final.playback.filter { $0.kind == "start" }.map(\.item), [first, unsaved])
        XCTAssertEqual(final.playback.filter { $0.kind == "stop" }.compactMap(\.session), [streamed, successor])
        XCTAssertEqual(Set(final.savedItems), [first, next])
        for kind in ["home-resume", "home-next-up"] {
            XCTAssertTrue(final.transport.contains { $0.kind == kind && $0.authorized == true && $0.status == 200 })
        }
    }

    // The pinned secondary choice survives a change between a server stream and the same saved Original.
    @MainActor
    func testStockSecondaryCaptionsFollowTheExactOfflineOriginal() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_EDITION_LOCAL_KEY"],
              let metadata = environment["MOONFIN_EDITION_OFFLINE_SECONDARY"] else {
            throw XCTSkip("Run with the disposable stock saved-Original subtitle fixture.")
        }
        continueAfterFailure = false
        let item = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let title = try XCTUnwrap(environment["MOONFIN_EDITION_TITLE"])
        let sibling = try XCTUnwrap(environment["MOONFIN_EDITION_SAVED_LATER"])
        struct Track: Decodable {
            let index: Int
            let title: String
            let cue: String
        }
        let stock = try JSONDecoder().decode([String: [String: Track]].self, from: Data(metadata.utf8))
        let tracks = try XCTUnwrap(stock[item])
        let siblingTracks = try XCTUnwrap(stock[sibling])
        let primary = try XCTUnwrap(tracks["eng"])
        let french = try XCTUnwrap(tracks["fra"])
        let spanish = try XCTUnwrap(tracks["spa"])
        let siblingPrimary = try XCTUnwrap(siblingTracks["eng"])
        let siblingFrench = try XCTUnwrap(siblingTracks["fra"])
        let legacySpanish = try XCTUnwrap(siblingTracks["spa"])
        XCTAssertEqual(french.index, siblingFrench.index)
        XCTAssertEqual(french.title, siblingFrench.title)
        XCTAssertNotEqual(french.cue, siblingFrench.cue)

        struct Receipt: Decodable {
            struct Event: Codable, Equatable {
                let kind: String
                let item: String
                let source: String
                let session: String?
                let method: String?
                let ticks: Int64?
                let status: Int?
                let subtitleIndex: Int?
                let authorized: Bool?
            }
            let transport: [Event]
            let blockedPlayback: [Event]
            let offline: Bool
            let savedItems: [String]
        }
        func request(_ action: String? = nil) async throws -> Receipt? {
            var request = URLRequest(url: url.appending(path: "fixture/local-episode" + (action.map { "/" + $0 } ?? "")))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            request.httpMethod = action == nil ? "GET" : "POST"
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, action == nil ? 200 : 204)
            return action == nil ? try JSONDecoder().decode(Receipt.self, from: data) : nil
        }
        func stockState() async throws -> Receipt {
            let value = try await request()
            return try XCTUnwrap(value)
        }
        func onlineEvents() async throws -> [Receipt.Event] {
            try await stockState().transport.filter { $0.kind != "bookmark" }
        }
        func awaitEvent(_ condition: (Receipt.Event) -> Bool, after offset: Int) async throws -> Receipt.Event {
            let deadline = ContinuousClock.now + .seconds(16)
            repeat {
                if let event = try await onlineEvents().dropFirst(offset).first(where: condition) { return event }
                try await Task.sleep(for: .milliseconds(140))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Receipt.Event?, "The exact stock playback event did not arrive.")
        }

        XCUIDevice.shared.orientation = .portrait
        let app = try openEditionViewer(address: address, environment: environment, additionalArguments: [
            "-applyEDL", "NO", "-maximumBitrate", "0", "-autoplayNextEpisode", "NO"
        ])
        defer { app.terminate() }
        selectTab("Settings", in: app)
        let settingsSearch = app.searchFields.firstMatch
        tap(settingsSearch, in: app)
        settingsSearch.typeText("secondary subtitles")
        tap(app.buttons["settings.search.result.secondary-subtitles"].firstMatch, in: app)
        let enabled = app.switches["settings.playback.secondarySubtitles.enabled"].firstMatch
        XCTAssertTrue(enabled.waitForExistence(timeout: 6), app.debugDescription)
        if enabled.value as? String == "0" { tap(enabled.switches.firstMatch, in: app) }
        XCTAssertEqual(enabled.value as? String, "1")
        tap(app.buttons["settings.playback.secondarySubtitles.language"].firstMatch, in: app)
        let spanishLanguage = app.buttons["settings.playback.secondarySubtitles.language.spa"].firstMatch
        for _ in 0..<5 where !spanishLanguage.isHittable { app.swipeUp() }
        tap(spanishLanguage, in: app)
        tap(app.navigationBars["Preferred Language"].buttons.firstMatch, in: app)

        let play = app.buttons["detail.play"].firstMatch
        let menu = app.buttons["playback.externalSubtitles"].firstMatch
        let primaryCue = app.staticTexts["playback.subtitleText"].firstMatch
        let secondaryCue = app.staticTexts["playback.secondarySubtitleText"].firstMatch
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60))
        func playerControl(_ control: XCUIElement) {
            if !control.isHittable { picture.tap() }
            tap(control, in: app)
        }
        func toggleNativeTransport() {
            let native = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause")).firstMatch
            if !native.isHittable { picture.tap() }
            XCTAssertTrue(native.waitForExistence(timeout: 6), app.debugDescription)
            let frame = native.frame
            let viewport = app.frame
            XCTAssertTrue(viewport.contains(CGPoint(x: frame.midX, y: frame.midY)))
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - viewport.minX, dy: frame.midY - viewport.minY)).tap()
        }
        func choosePrimary(_ track: Track) {
            playerControl(menu)
            let exact = app.buttons["playback.captions.primary.external.\(track.index)"].firstMatch
            tap(exact.exists ? exact : app.buttons[track.title].firstMatch, in: app)
            XCTAssertTrue(primaryCue.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(primaryCue.label, track.cue)
        }
        func chooseSecondary(_ track: Track?, checksRanking: Bool = false) {
            playerControl(menu)
            tap(app.buttons["playback.secondarySubtitle"].firstMatch, in: app)
            if checksRanking {
                let favored = app.buttons[spanish.title].firstMatch
                let alternate = app.buttons[french.title].firstMatch
                XCTAssertTrue(favored.waitForExistence(timeout: 6) && alternate.isHittable, app.debugDescription)
                XCTAssertLessThan(favored.frame.midY, alternate.frame.midY)
            }
            if let track {
                let exact = app.buttons["playback.captions.secondary.\(track.index)"].firstMatch
                tap(exact.exists ? exact : app.buttons[track.title].firstMatch, in: app)
            } else {
                let off = app.buttons["playback.captions.secondary.off"].firstMatch
                tap(off.exists ? off : app.buttons["Off"].firstMatch, in: app)
            }
        }
        func verifyBilingual(_ secondary: Track, named name: String) throws {
            XCTAssertTrue(secondaryCue.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(secondaryCue.label, secondary.cue)
            XCTAssertEqual(primaryCue.label, primary.cue)
            let screenshot = app.screenshot()
            let recognition = VNRecognizeTextRequest()
            try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
            let words = recognition.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ") ?? ""
            XCTAssertTrue(words.localizedCaseInsensitiveContains(primary.cue), words)
            XCTAssertTrue(words.localizedCaseInsensitiveContains(secondary.cue), words)
            let proof = XCTAttachment(screenshot: screenshot)
            proof.name = name
            proof.lifetime = .keepAlways
            add(proof)
        }
        func openExactDetails() {
            selectTab("Search", in: app)
            if play.isHittable { return }
            let search = app.searchFields.firstMatch
            tap(search, in: app)
            if search.value as? String != title { search.typeText(title) }
            tap(app.buttons["catalog.item.\(item)"].firstMatch, in: app)
            let fullDetails = app.buttons["detail.quickLook.fullDetails"].firstMatch
            if fullDetails.waitForExistence(timeout: 2) { tap(fullDetails, in: app) }
            XCTAssertTrue(play.waitForExistence(timeout: 6), app.debugDescription)
        }
        func openOnline(after offset: Int) async throws -> String {
            openExactDetails()
            let detailsSubtitles = app.buttons["detail.subtitles"].firstMatch
            for _ in 0..<5 where !detailsSubtitles.isHittable { app.swipeUp() }
            tap(detailsSubtitles, in: app)
            let picker = app.navigationBars["Subtitle Track"]
            XCTAssertTrue(picker.waitForExistence(timeout: 6), app.debugDescription)
            tap(app.buttons[primary.title].firstMatch, in: app)
            XCTAssertTrue(picker.waitForNonExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(detailsSubtitles.value as? String, primary.title)
            for _ in 0..<5 where !play.isHittable { app.swipeDown() }
            tap(play, in: app)
            let start = try await awaitEvent({ $0.kind == "start" && $0.item == item }, after: offset)
            XCTAssertEqual(start.source, item)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.status, 204)
            toggleNativeTransport()
            XCTAssertTrue(primaryCue.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(primaryCue.label, primary.cue)
            return try XCTUnwrap(start.session)
        }
        func closeOnline(_ session: String, after offset: Int) async throws {
            tap(app.revealPlayerCloseControl(), in: app)
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
            let stop = try await awaitEvent({ $0.kind == "stop" && $0.session == session }, after: offset)
            XCTAssertEqual(stop.item, item)
            XCTAssertEqual(stop.source, item)
            XCTAssertEqual(stop.status, 204)
        }
        func openDownloads() {
            selectTab("Downloads", in: app)
            if app.buttons["downloads.item.\(item)"].firstMatch.isHittable { return }
            let series = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "downloads.series.")).firstMatch
            tap(series, in: app)
        }
        func openLocal(_ saved: String) {
            tap(app.buttons["downloads.item.\(saved)"].firstMatch, in: app)
            toggleNativeTransport()
        }
        func closeLocal(_ saved: String) {
            tap(app.revealPlayerCloseControl(), in: app)
            XCTAssertTrue(app.buttons["downloads.item.\(saved)"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        }

        let seeded = try await stockState()
        XCTAssertEqual(Set(seeded.savedItems), [item, sibling])
        let beforeFirst = try await onlineEvents().count
        let first = try await openOnline(after: beforeFirst)
        XCTAssertFalse(secondaryCue.exists, "Language ranking must never select a secondary track.")
        chooseSecondary(french)
        try verifyBilingual(french, named: "Exact French choice on the original server session")
        try await closeOnline(first, after: beforeFirst)

        openDownloads()
        let beforeOffline = try await onlineEvents()
        _ = try await request("offline")
        let disconnected = try await stockState()
        XCTAssertTrue(disconnected.offline)
        openLocal(item)
        XCTAssertTrue(secondaryCue.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(secondaryCue.label, french.cue)
        if !menu.isHittable { picture.tap() }
        XCTAssertTrue(menu.waitForExistence(timeout: 6) && menu.isHittable, app.debugDescription)
        let cleared = secondaryCue.frame
        XCTAssertFalse(cleared.intersects(menu.frame), "The restored secondary caption must leave the real Subtitles control clear.")
        let toolbarProof = XCTAttachment(screenshot: app.screenshot())
        toolbarProof.name = "Restored offline secondary cue clears the visible toolbar"
        toolbarProof.lifetime = .keepAlways
        add(toolbarProof)
        toggleNativeTransport()
        let quietDeadline = ContinuousClock.now + .seconds(9)
        while secondaryCue.exists, secondaryCue.frame.minY >= cleared.minY, ContinuousClock.now < quietDeadline {
            try await Task.sleep(for: .milliseconds(160))
        }
        XCTAssertTrue(secondaryCue.exists)
        XCTAssertEqual(secondaryCue.label, french.cue)
        XCTAssertLessThan(secondaryCue.frame.minY, cleared.minY)
        let quietProof = XCTAttachment(screenshot: app.screenshot())
        quietProof.name = "Restored offline cue stays visible after the toolbar fades"
        quietProof.lifetime = .keepAlways
        add(quietProof)
        toggleNativeTransport()
        choosePrimary(primary)
        try verifyBilingual(french, named: "Exact French choice restored to the owned offline Original")
        chooseSecondary(spanish, checksRanking: true)
        try verifyBilingual(spanish, named: "Independent primary and new Spanish choice on the offline Original")
        closeLocal(item)

        openLocal(sibling)
        choosePrimary(siblingPrimary)
        XCTAssertTrue(secondaryCue.waitForNonExistence(timeout: 3), app.debugDescription)
        chooseSecondary(legacySpanish)
        XCTAssertTrue(secondaryCue.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(secondaryCue.label, legacySpanish.cue)
        XCTAssertEqual(primaryCue.label, siblingPrimary.cue)
        closeLocal(sibling)
        let offline = try await stockState()
        let offlineEvents = try await onlineEvents()
        XCTAssertTrue(offline.offline)
        XCTAssertTrue(offline.blockedPlayback.isEmpty)
        XCTAssertEqual(offlineEvents, beforeOffline, "The downloaded playback must need no server session or sidecar.")
        _ = try await request("online")
        let second = try await openOnline(after: beforeOffline.count)
        try verifyBilingual(spanish, named: "Exact choice made offline on the next server session")
        try await closeOnline(second, after: beforeOffline.count)

        openDownloads()
        let beforeOff = try await onlineEvents()
        _ = try await request("offline")
        openLocal(item)
        choosePrimary(primary)
        try verifyBilingual(spanish, named: "Last exact choice restored before deliberate Off")
        chooseSecondary(nil)
        XCTAssertTrue(secondaryCue.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(primaryCue.label, primary.cue)
        closeLocal(item)
        let localOff = try await stockState()
        let localOffEvents = try await onlineEvents()
        XCTAssertTrue(localOff.offline)
        XCTAssertTrue(localOff.blockedPlayback.isEmpty)
        XCTAssertEqual(localOffEvents, beforeOff)
        _ = try await request("online")
        let third = try await openOnline(after: beforeOff.count)
        XCTAssertTrue(secondaryCue.waitForNonExistence(timeout: 4), app.debugDescription)
        try await closeOnline(third, after: beforeOff.count)
        let history = try await onlineEvents()
        let sessions = [first, second, third]
        XCTAssertEqual(Set(sessions).count, 3)
        XCTAssertEqual(history.filter { $0.kind == "start" }.compactMap(\.session), sessions)
        XCTAssertEqual(history.filter { $0.kind == "stop" }.compactMap(\.session), sessions)
        let reads = history.dropFirst(beforeFirst).filter { $0.kind == "subtitle" }
        XCTAssertTrue(reads.allSatisfy { $0.authorized == true && $0.item == item && $0.source == item && $0.status == 200 })
        XCTAssertEqual(reads.filter { $0.subtitleIndex == french.index }.count, 1)
        XCTAssertEqual(reads.filter { $0.subtitleIndex == spanish.index }.count, 1)
    }

    // The pinned local-first resolver looks up a download without replacing the original queue.
    @MainActor
    func testStockEpisodeDetailsUsesTheOriginalAndKeepsTheOnlineSeriesQueue() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_EDITION_LOCAL_KEY"], let next = environment["MOONFIN_EDITION_NEXT_EPISODE"] else {
            throw XCTSkip("Run with the disposable stock Episode Details fixture.")
        }
        continueAfterFailure = false
        let first = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let title = try XCTUnwrap(environment["MOONFIN_EDITION_TITLE"])
        let nextTitle = try XCTUnwrap(environment["MOONFIN_EDITION_NEXT_TITLE"])
        let later = try XCTUnwrap(environment["MOONFIN_EDITION_SAVED_LATER"])
        let laterTitle = try XCTUnwrap(environment["MOONFIN_EDITION_SAVED_LATER_TITLE"])
        let caption = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT"])
        let captionTitle = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT_TITLE"])

        struct Receipt: Decodable {
            struct Event: Decodable {
                let kind: String
                let item: String
                let source: String
                let session: String?
                let method: String?
                let status: Int?
                let ticks: Int64?
            }
            let savedItems: [String]
            let bookmark: Int64?
            let completed: Bool
            let transport: [Event]
        }
        func state(until predicate: (Receipt) -> Bool = { _ in true }) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/local-episode"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let deadline = ContinuousClock.now + .seconds(14)
            repeat {
                let (data, response) = try await URLSession.shared.data(for: request)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                let receipt = try JSONDecoder().decode(Receipt.self, from: data)
                if predicate(receipt) { return receipt }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Receipt?, "The exact stock Episode receipt did not arrive.")
        }

        let app = try openEditionViewer(address: address, environment: environment, additionalArguments: [
            "-applyEDL", "YES", "-maximumBitrate", "0", "-autoplayNextEpisode", "YES",
            "-playback.nextUpDisplay", "extended", "-playback.nextUpTimeout", "7000"
        ])
        defer { app.terminate() }
        let seeded = try await state()
        XCTAssertEqual(Set(seeded.savedItems), [first, later])
        XCTAssertEqual(seeded.bookmark, 130_000_000)
        XCTAssertFalse(seeded.completed)
        XCTAssertTrue(seeded.transport.allSatisfy {
            $0.kind == "bookmark" && $0.item == first && $0.source == first
                && $0.session == nil && $0.method == nil && $0.ticks == 130_000_000 && $0.status == 204
        })

        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText(title)
        tap(app.buttons["catalog.item.\(first)"].firstMatch, in: app)
        let fullDetails = app.buttons["detail.quickLook.fullDetails"].firstMatch
        if fullDetails.waitForExistence(timeout: 2) { tap(fullDetails, in: app) }
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(play.label.contains("Resume"), play.label)
        tap(play, in: app)

        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60))
        let nativeTransport = app.buttons["Play/Pause"].firstMatch
        func toggleTransport() {
            if !nativeTransport.waitForExistence(timeout: 1) { picture.tap() }
            XCTAssertTrue(nativeTransport.waitForExistence(timeout: 5), app.debugDescription)
            let frame = nativeTransport.frame
            let viewport = app.frame
            XCTAssertTrue(!frame.isEmpty && viewport.contains(CGPoint(x: frame.midX, y: frame.midY)))
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - viewport.minX, dy: frame.midY - viewport.minY)).tap()
        }
        func showPlayerControl(_ control: XCUIElement) {
            if !control.isHittable { picture.tap() }
            tap(control, in: app)
        }
        func closePlayer() {
            tap(app.revealPlayerCloseControl(), in: app)
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        }

        toggleTransport()
        showPlayerControl(app.buttons["playback.timeline.open"].firstMatch)
        let elapsed = app.staticTexts["playback.timeline.elapsed"].firstMatch
        XCTAssertTrue(elapsed.waitForExistence(timeout: 6), app.debugDescription)
        let seconds = elapsed.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
        XCTAssertTrue((13...17).contains(seconds), "Episode Details should resume at the owner’s original bookmark: \(elapsed.label)")
        tap(app.buttons["Done"].firstMatch, in: app)
        showPlayerControl(app.buttons["playback.externalSubtitles"].firstMatch)
        let localCaption = app.buttons["playback.captions.primary.external.\(caption)"].firstMatch
        tap(localCaption.exists ? localCaption : app.buttons[captionTitle].firstMatch, in: app)
        let displayedCue = app.staticTexts["playback.subtitleText"].firstMatch
        XCTAssertTrue(displayedCue.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(displayedCue.label, "Caption for \(title)")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "The saved Episode resumes from Details with its own downloaded subtitle"
        attachment.lifetime = .keepAlways
        add(attachment)
        let playingLocal = try await state()
        let localTransport = playingLocal.transport.filter { $0.kind != "bookmark" }
        XCTAssertEqual(localTransport.map(\.kind), ["edl"])
        XCTAssertEqual(localTransport.first?.item, first)
        XCTAssertEqual(localTransport.first?.source, first)
        XCTAssertEqual(localTransport.first?.status, 404)
        XCTAssertFalse(playingLocal.completed)

        toggleTransport()
        let nextUp = app.buttons["playback.next-up.play"].firstMatch
        XCTAssertTrue(nextUp.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.staticTexts[nextTitle].exists, app.debugDescription)
        XCTAssertFalse(app.staticTexts[laterTitle].exists)
        let opened = try await state { receipt in
            receipt.completed && receipt.transport.contains { $0.kind == "start" && $0.item == next }
                && receipt.transport.contains { $0.kind == "media" && $0.item == next && $0.status == 206 }
        }
        XCTAssertEqual(opened.bookmark, 0)
        XCTAssertEqual(Set(opened.savedItems), [first, later])
        let nextStart = try XCTUnwrap(opened.transport.first { $0.kind == "start" })
        let nextSession = try XCTUnwrap(nextStart.session)
        XCTAssertEqual(nextStart.item, next)
        XCTAssertEqual(nextStart.source, next)
        XCTAssertEqual(nextStart.method, "DirectPlay")
        XCTAssertEqual(nextStart.status, 204)
        XCTAssertEqual(nextStart.ticks, 90_000_000)
        closePlayer()
        let closed = try await state { $0.transport.contains { $0.kind == "stop" && $0.session == nextSession } }
        let actual = closed.transport.filter { $0.kind != "bookmark" }
        XCTAssertEqual(actual.filter { ["negotiate", "start", "stop"].contains($0.kind) }.map(\.kind),
                       ["negotiate", "start", "stop"])
        XCTAssertEqual(actual.filter { $0.kind == "edl" }.map(\.status), [404, 200])
        XCTAssertTrue(actual.dropFirst().allSatisfy { $0.item == next && $0.source == next })
        XCTAssertEqual(actual.last { $0.kind == "stop" }?.status, 204)

        var edit = URLRequest(url: url.appending(path: "fixture/local-episode/edit"))
        edit.httpMethod = "POST"
        edit.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
        let (_, response) = try await URLSession.shared.data(for: edit)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        tap(play, in: app)
        let edited = try await state { receipt in
            receipt.transport.contains { $0.kind == "start" && $0.item == first }
                && receipt.transport.contains { $0.kind == "media" && $0.item == first && $0.status == 206 }
        }
        let amended = try XCTUnwrap(edited.transport.first { $0.kind == "start" && $0.item == first })
        let amendedSession = try XCTUnwrap(amended.session)
        XCTAssertNotEqual(amendedSession, nextSession)
        XCTAssertEqual(amended.source, first)
        XCTAssertEqual(amended.method, "DirectPlay")
        XCTAssertEqual(amended.ticks, 90_000_000)
        closePlayer()
        let final = try await state { $0.transport.contains { $0.kind == "stop" && $0.session == amendedSession } }
        XCTAssertEqual(final.transport.filter { ["negotiate", "start", "stop"].contains($0.kind) }.map(\.item),
                       [next, next, next, first, first, first])
        XCTAssertEqual(final.transport.filter { $0.kind == "stop" }.map(\.status), [204, 204])
        XCTAssertTrue(final.transport.filter { $0.kind == "edl" && $0.item == first && $0.status != 404 }
            .allSatisfy { $0.source == first && ($0.status == 200 || $0.status == 304) })
        XCTAssertTrue(final.transport.contains { $0.kind == "edl" && $0.item == first && $0.source == first && $0.status == 200 })
        XCTAssertFalse(final.transport.contains { $0.item == later })
    }

    // test/playback/local_first_stream_from_server_test.dart covers the local default and one-shot server route.
    @MainActor
    func testStockMovieDetailsUsesTheMatchingOriginalAndCanPlayFromServerOnce() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_EDITION_LOCAL_KEY"] else {
            throw XCTSkip("Run with the disposable stock Movie Details fixture.")
        }
        continueAfterFailure = false
        let item = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let title = try XCTUnwrap(environment["MOONFIN_EDITION_TITLE"])
        let alternate = try XCTUnwrap(environment["MOONFIN_EDITION_SELECTION"])
        let alternateSource = try XCTUnwrap(environment["MOONFIN_EDITION_SOURCE"])
        let primary = try XCTUnwrap(environment["MOONFIN_EDITION_PRIMARY"])
        let primarySource = try XCTUnwrap(environment["MOONFIN_EDITION_PRIMARY_SOURCE"])
        let captionID = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT"])
        let captionTitle = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT_TITLE"])
        XCTAssertNotEqual(alternateSource, primarySource)

        struct Receipt: Decodable {
            struct Event: Decodable {
                let kind: String
                let item: String
                let source: String
                let session: String?
                let method: String?
                let status: Int?
                let ticks: Int64?
            }
            let transport: [Event]
            let localFileExists: Bool
            let bookmark: Int64?
        }
        func receipt(route: String = "fixture/local-first", method: String = "GET",
                     until accepts: ([Receipt.Event]) -> Bool = { _ in true }) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let deadline = ContinuousClock.now + .seconds(12)
            repeat {
                let (data, response) = try await URLSession.shared.data(for: request)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                let state = try JSONDecoder().decode(Receipt.self, from: data)
                if accepts(state.transport) { return state }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Receipt?, "The exact stock playback receipt did not arrive.")
        }

        let app = try openEditionViewer(address: address, environment: environment)
        defer { app.terminate() }
        let seeded = try await receipt()
        XCTAssertTrue(seeded.localFileExists)
        XCTAssertEqual(seeded.bookmark, 30_000_000)
        XCTAssertTrue(seeded.transport.isEmpty)

        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText(title)
        func openMovieDetails() {
            tap(app.buttons["catalog.item.\(item)"].firstMatch, in: app)
            let fullDetails = app.buttons["detail.quickLook.fullDetails"].firstMatch
            if fullDetails.waitForExistence(timeout: 2) { tap(fullDetails, in: app) }
        }
        openMovieDetails()
        let play = app.buttons["detail.play"].firstMatch
        let versions = app.buttons["detail.version"].firstMatch
        func chooseEdition(_ name: String) {
            for _ in 0..<5 where !versions.isHittable { app.swipeUp() }
            tap(versions, in: app)
            tap(app.buttons[name].firstMatch, in: app)
            XCTAssertTrue(versions.label.contains(name) || (versions.value as? String)?.contains(name) == true)
            for _ in 0..<5 where !play.isHittable { app.swipeDown() }
        }
        func closePlayer() {
            tap(app.revealPlayerCloseControl(), in: app)
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        }
        func showPlayerControl(_ control: XCUIElement) {
            if !control.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap() }
            tap(control, in: app)
        }

        chooseEdition(alternate)
        XCTAssertTrue(play.label.contains("Resume"), play.label)
        tap(play, in: app)
        let nativeTransport = app.buttons["Play/Pause"].firstMatch
        if !nativeTransport.waitForExistence(timeout: 2) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap()
        }
        XCTAssertTrue(nativeTransport.waitForExistence(timeout: 5), app.debugDescription)
        let frame = nativeTransport.frame
        let viewport = app.frame
        XCTAssertTrue(!frame.isEmpty && viewport.contains(CGPoint(x: frame.midX, y: frame.midY)))
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - viewport.minX, dy: frame.midY - viewport.minY)).tap()
        let timeline = app.buttons["playback.timeline.open"].firstMatch
        showPlayerControl(timeline)
        let elapsed = app.staticTexts["playback.timeline.elapsed"].firstMatch
        XCTAssertTrue(elapsed.waitForExistence(timeout: 5), app.debugDescription)
        let seconds = elapsed.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
        XCTAssertTrue((3...7).contains(seconds), "Local Details Resume should use the saved source clock: \(elapsed.label)")
        tap(app.buttons["Done"].firstMatch, in: app)
        showPlayerControl(app.buttons["playback.externalSubtitles"].firstMatch)
        let localCaption = app.buttons["playback.captions.primary.external.\(captionID)"].firstMatch
        tap(localCaption.exists ? localCaption : app.buttons[captionTitle].firstMatch, in: app)
        let displayedCue = app.staticTexts["playback.subtitleText"].firstMatch
        XCTAssertTrue(displayedCue.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(displayedCue.label, "Z Alternate caption")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "The selected Original resumes in Movie Details with its saved alternate caption"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        closePlayer()
        let closedLocal = try await receipt()
        XCTAssertEqual(closedLocal.transport.map(\.kind), ["edl"])
        XCTAssertEqual(closedLocal.transport.first?.item, item)
        XCTAssertEqual(closedLocal.transport.first?.source, alternateSource)
        XCTAssertEqual(closedLocal.transport.first?.status, 404)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(closedLocal.bookmark), 30_000_000)

        func verifyOnline(after prior: Int, source: String, editLookups: Int = 1, minimumStart: Int64? = nil) async throws -> Int {
            let opened = try await receipt { events in
                events.dropFirst(prior).contains { $0.kind == "start" && $0.source == source }
                    && events.dropFirst(prior).contains { $0.kind == "media" && $0.source == source && $0.status == 206 }
            }
            let active = opened.transport.dropFirst(prior)
            let start = try XCTUnwrap(active.first { $0.kind == "start" })
            let session = try XCTUnwrap(start.session)
            XCTAssertEqual(start.item, item)
            XCTAssertEqual(start.source, source)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.status, 204)
            if let minimumStart { XCTAssertGreaterThanOrEqual(try XCTUnwrap(start.ticks), minimumStart) }
            closePlayer()
            let closed = try await receipt { $0.contains { event in event.kind == "stop" && event.session == session } }
            let phase = closed.transport.dropFirst(prior)
            let transitions = phase.filter { ["negotiate", "start", "stop"].contains($0.kind) }
            XCTAssertEqual(transitions.map(\.kind), ["negotiate", "start", "stop"])
            XCTAssertEqual(transitions.map(\.item), [item, item, item])
            XCTAssertEqual(transitions.map(\.source), [source, source, source])
            XCTAssertEqual(transitions.last?.session, session)
            XCTAssertEqual(transitions.last?.status, 204)
            XCTAssertTrue(phase.filter { $0.kind == "media" }.allSatisfy { $0.source == source })
            let edits = phase.filter { $0.kind == "edl" }
            XCTAssertEqual(edits.count, editLookups)
            XCTAssertTrue(edits.allSatisfy {
                $0.item == item && $0.source == source && (minimumStart == nil ? $0.status == 404 : $0.status == 200 || $0.status == 304)
            }, "The exact selected EDL states were \(edits.map(\.status)).")
            if editLookups > 1 {
                XCTAssertEqual(phase.first?.kind, "edl")
                XCTAssertEqual(phase.first?.status, 200)
            } else {
                XCTAssertEqual(phase.first?.kind, "negotiate")
            }
            return closed.transport.count
        }

        play.press(forDuration: 0.8)
        let bypass = app.buttons["detail.playFromServer"].firstMatch
        tap(bypass.exists ? bypass : app.buttons["Play from Server"].firstMatch, in: app)
        let closedBypass = try await verifyOnline(after: closedLocal.transport.count, source: alternateSource)

        tap(play, in: app)
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 7), app.debugDescription)
        closePlayer()
        let returnedLocal = try await receipt()
        let returnedEvents = returnedLocal.transport.dropFirst(closedBypass)
        XCTAssertEqual(returnedEvents.map(\.kind), ["edl"], "The explicit server action applies to one play only.")
        XCTAssertEqual(returnedEvents.first?.source, alternateSource)
        XCTAssertEqual(returnedEvents.first?.status, 404)

        func setEDLHold(_ action: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/local-first/" + action))
            request.httpMethod = "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        try await setEDLHold("hold")
        tap(play, in: app)
        _ = try await receipt { $0.dropFirst(returnedLocal.transport.count).contains { $0.kind == "edl-held" } }
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        try await setEDLHold("release")
        _ = try await receipt { $0.dropFirst(returnedLocal.transport.count).contains { $0.kind == "edl" && $0.status == 404 } }
        XCTAssertFalse(app.buttons["playback.information.open"].waitForExistence(timeout: 2))
        let cancelled = try await receipt()
        XCTAssertEqual(cancelled.transport.dropFirst(returnedLocal.transport.count).map(\.kind), ["edl-held", "edl"])
        XCTAssertEqual(cancelled.bookmark, returnedLocal.bookmark)

        openMovieDetails()
        chooseEdition(primary)
        tap(play, in: app)
        let closedPrimary = try await verifyOnline(after: cancelled.transport.count, source: primarySource)

        chooseEdition(alternate)
        let authored = try await receipt(route: "fixture/local-first/edit", method: "POST")
        XCTAssertTrue(authored.localFileExists)
        tap(play, in: app)
        let closedEdited = try await verifyOnline(after: closedPrimary, source: alternateSource, editLookups: 2, minimumStart: 70_000_000)

        let removed = try await receipt(method: "POST")
        XCTAssertFalse(removed.localFileExists)
        tap(play, in: app)
        _ = try await verifyOnline(after: closedEdited, source: alternateSource, minimumStart: 70_000_000)
    }

    // test/offline/offline_media_segments_test.dart keeps exact video segments with a downloaded Original.
    @MainActor
    func testStockDownloadedOriginalPreservesAuthorizedMarkersWhenOffline() async throws {
        struct Clip: Decodable {
            let id: String
            let title: String
            let source: String
            let runtime: Int64
        }
        struct Receipt: Decodable {
            struct Event: Decodable {
                let kind: String
                let item: String?
                let source: String?
                let status: Int?
                let authorized: Bool?
                let substituted: Bool?
            }
            struct Copy: Decodable {
                let item: String
                let source: String?
                let runtime: Int64?
                let exact: Bool
                let bookmark: Int64?
                let hasMarkers: Bool
            }
            let offline: Bool
            let local: [Copy]
            let transport: [Event]
            let blockedPlayback: [Event]
        }
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_OFFLINE_MARKERS_KEY"], let items = environment["MOONFIN_OFFLINE_MARKER_ITEMS"]
        else { throw XCTSkip("Run the disposable stock Jellyfin offline marker fixture.") }
        continueAfterFailure = false

        func read(_ disconnect: Bool = false) async throws -> Receipt? {
            let path = "fixture/offline-markers" + (disconnect ? "/disconnect" : "")
            var request = URLRequest(url: url.appending(path: path))
            request.httpMethod = disconnect ? "POST" : "GET"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (bytes, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, disconnect ? 204 : 200)
            return disconnect ? nil : try JSONDecoder().decode(Receipt.self, from: bytes)
        }
        func waitForReceipt(_ description: String, seconds: Int = 24, matches: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var receipt: Receipt
            repeat {
                let next = try await read()
                receipt = try XCTUnwrap(next)
                if matches(receipt) { return receipt }
                try await Task.sleep(for: .milliseconds(160))
            } while ContinuousClock.now < deadline
            XCTFail(description)
            return receipt
        }

        let clips = try JSONDecoder().decode([Clip].self, from: Data(items.utf8))
        XCTAssertEqual(clips.count, 2)
        let marked = clips[0]
        let sibling = clips[1]
        XCTAssertNotEqual(marked.id, sibling.id)
        XCTAssertTrue(clips.allSatisfy { $0.id == $0.source && $0.runtime == 650_000_000 })
        XCUIDevice.shared.orientation = .portrait
        let app = try openEditionViewer(address: address, environment: environment,
            additionalArguments: ["-siloMediaSegmentActions", "intro:askToSkip,commercial:skip,preview:askToSkip,outro:doNothing",
                                  "-autoplayNextEpisode", "NO", "-applyEDL", "YES"])
        defer { app.terminate() }

        func downloadOriginal(_ clip: Clip, replacingSearch: Bool = false) {
            if !replacingSearch { selectTab("Search", in: app) }
            let search = app.searchFields.firstMatch
            if replacingSearch {
                tap(search.buttons["Clear text"].firstMatch, in: app)
            } else {
                tap(search, in: app)
            }
            search.typeText(clip.title)
            tap(app.buttons["catalog.item." + clip.id].firstMatch, in: app)
            let download = app.buttons["detail.download"].firstMatch
            for _ in 0..<6 where !download.isHittable { app.swipeUp() }
            tap(download, in: app)
            tap(app.buttons["Original"].firstMatch, in: app)
            let close = app.buttons["detail.quickLook.close"].firstMatch
            tap(close.exists ? close : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        }

        downloadOriginal(marked)
        _ = try await waitForReceipt("The marked Original and its authorized stock segment rows must be durable.", seconds: 36) {
            $0.local.contains { $0.item == marked.id && $0.exact && $0.hasMarkers }
        }
        downloadOriginal(sibling, replacingSearch: true)
        let saved = try await waitForReceipt("Replacing the sibling response must leave its downloaded Original usable.", seconds: 36) {
            $0.local.contains { $0.item == sibling.id && $0.exact } &&
                $0.transport.contains { $0.kind == "segments" && $0.item == sibling.id && $0.substituted == true }
        }
        XCTAssertEqual(saved.local.map(\.item).sorted(), clips.map(\.id).sorted())
        XCTAssertTrue(saved.local.allSatisfy { $0.source == $0.item && $0.runtime == 650_000_000 })
        XCTAssertEqual(saved.local.first { $0.item == sibling.id }?.hasMarkers, false)
        let savedOriginal = try XCTUnwrap(saved.local.first { $0.item == marked.id })
        XCTAssertEqual(savedOriginal.bookmark ?? 0, 0, "The first offline marker must load from an original-time zero start.")
        XCTAssertEqual(Set(saved.transport.filter { $0.kind == "download" && ($0.status == 200 || $0.status == 206)
            && $0.authorized == true }.compactMap(\.item)), Set(clips.map(\.id)))
        XCTAssertTrue(saved.transport.contains { $0.kind == "segments" && $0.item == marked.id && $0.authorized == true && $0.status == 200 })
        XCTAssertTrue(saved.transport.contains { $0.kind == "segments" && $0.item == sibling.id && $0.authorized == true && $0.substituted == true })

        let closeSearch = app.navigationBars.buttons["Close"].firstMatch
        if closeSearch.isHittable { closeSearch.tap() }
        selectTab("Downloads", in: app)
        let first = app.buttons["downloads.item." + marked.id].firstMatch
        let other = app.buttons["downloads.item." + sibling.id].firstMatch
        if !first.isHittable {
            let series = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "downloads.series.")).firstMatch
            tap(series, in: app)
        }
        XCTAssertTrue(first.waitForExistence(timeout: 8) && other.exists, app.debugDescription)
        _ = try await read(true)

        typealias Pixel = (red: UInt8, green: UInt8, blue: UInt8)
        func picture() throws -> Pixel {
            let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            let width = 100, height = 160
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
                let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: info) else { return false }
                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            XCTAssertTrue(drawn)
            let offset = (height * 46 / 100 * width + width / 8) * 4
            return (pixels[offset], pixels[offset + 1], pixels[offset + 2])
        }
        func verifyPicture(_ thought: String, within seconds: Int, matches: (Pixel) -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(seconds)
            repeat {
                if matches(try picture()) { return }
                try await Task.sleep(for: .milliseconds(180))
            } while ContinuousClock.now < deadline
            XCTFail(thought)
        }

        tap(first, in: app)
        let skipIntro = app.buttons["playback.marker.intro"].firstMatch
        XCTAssertTrue(skipIntro.waitForExistence(timeout: 8), app.debugDescription)
        try await verifyPicture("The offline Intro must show its authored red source frame.", within: 3) {
            $0.red > 180 && $0.green < 55 && $0.blue < 55
        }
        tap(skipIntro, in: app)
        let afterAsk = ContinuousClock.now
        try await verifyPicture("Ask lands in the authored blue story at second 12.", within: 6) {
            $0.red < 55 && $0.green < 55 && $0.blue > 180
        }
        XCTAssertTrue(skipIntro.waitForNonExistence(timeout: 3), app.debugDescription)
        try await verifyPicture("Automatic Commercial reaches the green story before the unskipped original could.", within: 15) {
            $0.red < 55 && $0.green > 180 && $0.blue < 55
        }
        XCTAssertLessThan(ContinuousClock.now - afterAsk, .seconds(20))
        tap(app.revealPlayerCloseControl(), in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 8), app.debugDescription)
        let closed = try await waitForReceipt("The original-clock bookmark is saved without reopening the server.") {
            ($0.local.first { $0.item == marked.id }?.bookmark ?? 0) >= 380_000_000
        }
        XCTAssertTrue(closed.offline)

        tap(other, in: app)
        try await verifyPicture("The sibling still plays its own unmarked purple Original.", within: 6) {
            $0.red > 180 && $0.green < 55 && $0.blue > 180
        }
        XCTAssertFalse(skipIntro.exists, "A same-runtime sibling must never adopt the original's marker.")
        XCTAssertFalse(app.buttons["Skip Commercial"].exists)
        tap(app.revealPlayerCloseControl(), in: app)
        XCTAssertTrue(other.waitForExistence(timeout: 8), app.debugDescription)
        let final = try await waitForReceipt("Both exact Originals remain available offline.") { $0.offline && $0.local.count == 2 }
        XCTAssertTrue(final.local.allSatisfy(\.exact))
        XCTAssertTrue(final.blockedPlayback.isEmpty, "The player must never ask the server for missing offline markers or streaming.")
        XCTAssertFalse(final.transport.contains { ["start", "negotiate", "media", "stop", "bookmark"].contains($0.kind) })
        XCTAssertEqual(final.transport.filter { $0.kind == "segments" }.count, saved.transport.filter { $0.kind == "segments" }.count)
    }


    @MainActor
    func testSelectingAlternateOriginalDownloadsAndOpensItOffline() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable alternate-edition fixture.")
        }
        let title = try XCTUnwrap(environment["MOONFIN_EDITION_TITLE"])
        let item = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let version = try XCTUnwrap(environment["MOONFIN_EDITION_SELECTION"])
        continueAfterFailure = false
        let app = try openEditionViewer(address: address, environment: environment)
        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText(title)
        tap(app.buttons["catalog.item.\(item)"].firstMatch, in: app)

        let versions = app.buttons["detail.version"].firstMatch
        for _ in 0..<5 where !versions.isHittable { app.swipeUp() }
        tap(versions, in: app)
        tap(app.buttons[version].firstMatch, in: app)
        XCTAssertTrue(versions.label.contains(version) || (versions.value as? String)?.contains(version) == true)

        let download = app.buttons["detail.download"].firstMatch
        for _ in 0..<6 where !download.isHittable { app.swipeDown() }
        tap(download, in: app)
        tap(app.buttons["Original"].firstMatch, in: app)
        let closeQuickLook = app.buttons["detail.quickLook.close"].firstMatch
        tap(closeQuickLook.exists ? closeQuickLook : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        let closeSearch = app.navigationBars.buttons["Close"].firstMatch
        if closeSearch.isHittable { closeSearch.tap() }
        selectTab("Downloads", in: app)
        let saved = app.buttons["downloads.item.\(item)"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 30), app.debugDescription)
        tap(saved, in: app)
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 10), app.debugDescription)
        let close = app.revealPlayerCloseControl()
        if !close.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
        tap(close, in: app)
    }

    // test/offline/download_subtitle_repair_test.dart verifies the exact selected-source PGS sidecar request.
    @MainActor
    func testStockMobileDownloadRendersTheExactEmbeddedPGSOffline() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_MOBILE_PGS_KEY"] else {
            throw XCTSkip("Run the signed stock Jellyfin Mobile PGS fixture.")
        }
        continueAfterFailure = false
        executionTimeAllowance = 360

        struct Receipt: Decodable {
            struct Movie: Decodable {
                let item: String
                let title: String
                let source: String
                let bitmap: Int
                let text: Int
                let caption: String
                let bitmapRoute: String
            }
            struct Saved: Decodable { let item: String; let source: String?; let captions: [Int] }
            struct Download: Decodable {
                let item: String
                let source: String?
                let subtitles: String?
                let width: String?
                let status: Int
                let authorized: Bool
            }
            struct CaptionRead: Decodable { let path: String; let status: Int; let authorized: Bool }
            struct OfflineRequest: Decodable {
                let method: String
                let endpoint: String
                let forwarded: Bool
            }
            let assets: [Movie]
            let saved: [Saved]
            let downloads: [Download]
            let captionReads: [CaptionRead]
            let offline: Bool
            let offlineRequests: [OfflineRequest]
            let shellRefreshEndpoints: [String]
            let onlinePlaybackReports: [String]
        }

        func stock(_ offline: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: offline ? "fixture/mobile-pgs-offline" : "fixture/mobile-pgs-state"))
            request.httpMethod = offline ? "POST" : "GET"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func waitForStock(_ description: String, after predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(85)
            var latest = try await stock()
            while !predicate(latest), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(220))
                latest = try await stock()
            }
            XCTAssertTrue(predicate(latest), description)
            return latest
        }

        let initial = try await stock()
        XCTAssertEqual(initial.assets.count, 2)
        let good = try XCTUnwrap(initial.assets.first)
        let refused = try XCTUnwrap(initial.assets.last)
        XCTAssertEqual(good.bitmap, refused.bitmap)
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0", "-resumePlayback", "YES",
                               "-detailStyleDefault", "native", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        let home = app.navigationBars["Home"]
        if !home.waitForExistence(timeout: 4) {
            let savedViewer = try XCTUnwrap(environment["MOONFIN_MOBILE_PGS_VIEWER"])
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", savedViewer + ",")).firstMatch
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
        // Isolate real playback reporting from the optional dashboard entries for the conversions.
        if reporting.value as? String != "0" {
            let control = reporting.switches.firstMatch
            if control.exists { tap(control, in: app) }
            else { reporting.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
        }
        XCTAssertEqual(reporting.value as? String, "0", app.debugDescription)
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)

        func download(_ movie: Receipt.Movie, replacingSearch: Bool = false) {
            if !replacingSearch { selectTab("Search", in: app) }
            let search = app.searchFields.firstMatch
            tap(search, in: app)
            let clear = search.buttons["Clear text"].firstMatch
            if clear.isHittable { clear.tap() }
            let entry = search.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5))
            entry.tap()
            if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { entry.tap() }
            search.typeText(movie.title)
            tap(app.buttons["catalog.item.\(movie.item)"].firstMatch, in: app)
            let details = app.buttons["detail.quickLook.fullDetails"].firstMatch
            if details.waitForExistence(timeout: 2), details.isHittable { tap(details, in: app) }
            let downloadAction = app.buttons["detail.download"].firstMatch
            for _ in 0..<5 where !downloadAction.isHittable { app.swipeUp() }
            tap(downloadAction, in: app)
            tap(app.buttons["Mobile (360p)"].firstMatch, in: app)
            let back = app.navigationBars.buttons["BackButton"].firstMatch
            let quickLookClose = app.buttons["detail.quickLook.close"].firstMatch
            if back.isHittable { tap(back, in: app) }
            if quickLookClose.isHittable { tap(quickLookClose, in: app) }
        }

        download(good)
        _ = try await waitForStock("The exact Mobile movie must store both the embedded bitmap and independent text.") { state in
            state.saved.contains { $0.item == good.item && $0.source == good.source && Set($0.captions) == [good.bitmap, good.text] }
                && state.captionReads.contains { $0.path == good.bitmapRoute && $0.authorized && $0.status == 200 }
        }
        download(refused, replacingSearch: true)
        let completed = try await waitForStock("A denied exact bitmap must leave its usable Mobile video and text.") { state in
            state.saved.contains { $0.item == refused.item && $0.source == refused.source && $0.captions == [refused.text] }
                && state.captionReads.contains { $0.path == refused.bitmapRoute && $0.authorized && $0.status == 403 }
        }
        let actualTransfers = completed.downloads.filter { $0.status == 200 }
        XCTAssertEqual(Set(actualTransfers.map(\.item)), [good.item, refused.item])
        XCTAssertTrue(actualTransfers.allSatisfy { $0.authorized && $0.item == $0.source && $0.subtitles == "-1" && $0.width == "640" })
        XCTAssertTrue(completed.onlinePlaybackReports.isEmpty)

        let closeSearch = app.navigationBars.buttons["Close"].firstMatch
        if closeSearch.isHittable { closeSearch.tap() }
        selectTab("Downloads", in: app)
        let goodRow = app.buttons["downloads.item.\(good.item)"].firstMatch
        let refusedRow = app.buttons["downloads.item.\(refused.item)"].firstMatch
        XCTAssertTrue(goodRow.waitForExistence(timeout: 10) && refusedRow.exists, app.debugDescription)
        let gated = try await stock(true)
        XCTAssertTrue(gated.offline)
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60))
        let timeline = app.buttons["playback.timeline.open"].firstMatch
        let menu = app.buttons["playback.externalSubtitles"].firstMatch
        let image = app.images["playback.subtitleBitmap"].firstMatch
        let text = app.staticTexts["playback.subtitleText"].firstMatch

        func tapControl(_ control: XCUIElement) {
            if !control.waitForExistence(timeout: 2) || !control.isHittable { picture.tap() }
            tap(control, in: app)
        }
        func pausedClock() -> Int {
            tapControl(timeline)
            let label = app.staticTexts["playback.timeline.elapsed"]
            XCTAssertTrue(label.waitForExistence(timeout: 5), app.debugDescription)
            let values = label.label.split(separator: ":").compactMap { Int($0) }
            XCTAssertFalse(values.isEmpty)
            tap(app.buttons["Done"].firstMatch, in: app)
            return values.reduce(0) { $0 * 60 + $1 }
        }
        func jump(to position: CGFloat) {
            tapControl(timeline)
            let slider = app.sliders["Playback Position"].firstMatch
            XCTAssertTrue(slider.waitForExistence(timeout: 5))
            slider.adjust(toNormalizedSliderPosition: position / 17)
            tap(app.buttons["Jump to Position"].firstMatch, in: app)
            XCTAssertTrue(app.navigationBars["Playback Timeline"].waitForNonExistence(timeout: 6), app.debugDescription)
        }
        func chooseText(_ item: Receipt.Movie) {
            tapControl(menu)
            let exact = app.buttons["playback.captions.primary.external.\(item.text)"].firstMatch
            let named = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "English")).firstMatch
            tap(exact.exists ? exact : named, in: app)
            XCTAssertTrue(text.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(text.label, item.caption)
        }

        tap(goodRow, in: app)
        tapControl(app.buttons["Pause"].firstMatch)
        jump(to: 3.75)
        let clock = pausedClock()
        XCTAssertTrue((3...4).contains(clock))
        chooseText(good)
        XCTAssertEqual(pausedClock(), clock)
        tapControl(menu)
        let exactBitmap = app.buttons["playback.captions.primary.external.\(good.bitmap)"].firstMatch
        let namedBitmap = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "PGS")).firstMatch
        tap(exactBitmap.exists ? exactBitmap : namedBitmap, in: app)
        XCTAssertTrue(image.waitForExistence(timeout: 8), app.debugDescription)
        let drawn = try await waitsForBitmap(drawn: true)
        XCTAssertTrue(drawn)
        XCTAssertFalse(text.exists)
        XCTAssertEqual(pausedClock(), clock)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Exact embedded PGS pixels on the saved Jellyfin Mobile MP4"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        jump(to: 11.6)
        XCTAssertTrue(image.waitForNonExistence(timeout: 6))
        XCTAssertTrue((11...12).contains(pausedClock()))
        jump(to: 3.75)
        XCTAssertTrue(image.waitForExistence(timeout: 6))
        let returnedClock = pausedClock()
        XCTAssertTrue((3...4).contains(returnedClock))
        tapControl(menu)
        tap(app.buttons["Off"].firstMatch, in: app)
        XCTAssertTrue(image.waitForNonExistence(timeout: 6))
        let cleared = try await waitsForBitmap(drawn: false)
        XCTAssertTrue(cleared)
        XCTAssertEqual(pausedClock(), returnedClock)
        let beforeClose = try await stock()
        XCTAssertTrue(beforeClose.offlineRequests.isEmpty)
        tapControl(app.playerCloseControl)
        XCTAssertTrue(goodRow.waitForExistence(timeout: 8))
        let afterClose = try await waitForStock("Closing playback refreshes the existing Home catalog.") { !$0.offlineRequests.isEmpty }
        func assertOnlyBlockedHomeRefresh(_ state: Receipt) {
            for request in state.offlineRequests {
                XCTAssertFalse(request.forwarded, request.endpoint)
                XCTAssertEqual(request.method, "GET", request.endpoint)
                XCTAssertTrue(state.shellRefreshEndpoints.contains(request.endpoint), request.endpoint)
            }
            XCTAssertTrue(state.onlinePlaybackReports.isEmpty)
        }
        assertOnlyBlockedHomeRefresh(afterClose)

        tap(refusedRow, in: app)
        tapControl(app.buttons["Pause"].firstMatch)
        jump(to: 5.25)
        let refusedClock = pausedClock()
        XCTAssertTrue((4...6).contains(refusedClock), "The refused Movie must reach its authored text cue at the source clock, got \(refusedClock).")
        chooseText(refused)
        XCTAssertEqual(pausedClock(), refusedClock)
        tapControl(menu)
        XCTAssertFalse(app.buttons["playback.captions.primary.external.\(refused.bitmap)"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "PGS")).firstMatch.exists)
        tap(app.buttons["Off"].firstMatch, in: app)
        let playable = try await waitsForBitmap(drawn: false)
        XCTAssertTrue(playable, "An extraction refusal must preserve the playable, unburned Mobile MP4.")
        tapControl(app.playerCloseControl)
        XCTAssertTrue(refusedRow.waitForExistence(timeout: 8))
        let final = try await stock()
        XCTAssertTrue(final.offline)
        assertOnlyBlockedHomeRefresh(final)
    }

    @MainActor
    func testStockAlternatePGSRepairsAndRendersOfflineAtTheSavedClock() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_EDITION_PGS_GATE"] else {
            throw XCTSkip("Run the disposable signed stock offline PGS fixture.")
        }
        continueAfterFailure = false
        let itemID = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let bitmapID = try XCTUnwrap(environment["MOONFIN_EDITION_PGS_TRACK"])
        let app = try openEditionViewer(address: address, environment: environment)
        selectTab("Downloads", in: app)
        let saved = app.buttons["downloads.item.\(itemID)"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))

        struct Receipt: Decodable {
            let offline: Bool
            let episodeReads: Int
            let videoReads: Int
        }
        func receipt(_ route: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        let stoppedProvider = try await receipt("details-offline", method: "POST")
        XCTAssertTrue(stoppedProvider.offline)
        tap(saved, in: app)

        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60))
        func tapControl(_ control: XCUIElement) {
            if !control.waitForExistence(timeout: 2) || !control.isHittable { picture.tap() }
            XCTAssertTrue(control.isHittable, app.debugDescription)
            control.tap()
        }
        let pause = app.buttons["Pause"].firstMatch
        tapControl(pause)
        let timeline = app.buttons["playback.timeline.open"]
        func pausedElapsed() -> Int {
            tapControl(timeline)
            let label = app.staticTexts["playback.timeline.elapsed"]
            XCTAssertTrue(label.waitForExistence(timeout: 5))
            let parts = label.label.split(separator: ":").compactMap { Int($0) }
            XCTAssertFalse(parts.isEmpty)
            tap(app.buttons["Done"].firstMatch, in: app)
            return parts.reduce(0) { $0 * 60 + $1 }
        }
        let original = pausedElapsed()
        XCTAssertTrue((2...8).contains(original), "The local MP4 should resume near its saved three seconds.")
        let menu = app.buttons["playback.externalSubtitles"]
        tapControl(menu)
        tap(app.buttons["Kept alternate French"].firstMatch, in: app)
        let existingText = app.staticTexts["playback.subtitleText"]
        XCTAssertTrue(existingText.waitForExistence(timeout: 6))
        XCTAssertEqual(existingText.label, "Z Alternate caption")

        tapControl(menu)
        let exactBitmap = app.buttons["playback.captions.primary.external.\(bitmapID)"].firstMatch
        let bitmap = exactBitmap.exists ? exactBitmap
            : app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "PGS")).firstMatch
        XCTAssertTrue(bitmap.waitForExistence(timeout: 6), "The repaired exact alternate PGS track must be selectable offline.")
        tap(bitmap, in: app)
        let image = app.images["playback.subtitleBitmap"].firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 8))
        XCTAssertFalse(existingText.exists)
        let drawn = try await waitsForBitmap(drawn: true)
        XCTAssertTrue(drawn, "The genuine palette and RLE glyph pixels should be visible in the offline MP4.")
        XCTAssertEqual(pausedElapsed(), original)

        if environment["MOONFIN_EDITION_PGS_LARGE"] == "1" {
            func jump(to fraction: CGFloat) {
                tapControl(timeline)
                let slider = app.sliders["Playback Position"].firstMatch
                XCTAssertTrue(slider.waitForExistence(timeout: 5))
                slider.adjust(toNormalizedSliderPosition: fraction)
                tap(app.buttons["Jump to Position"].firstMatch, in: app)
                XCTAssertTrue(app.navigationBars["Playback Timeline"].waitForNonExistence(timeout: 6))
            }
            jump(to: 0.8)
            XCTAssertTrue(image.waitForNonExistence(timeout: 5), "A paused jump past the authored clear removes the 4K bitmap.")
            let afterClear = pausedElapsed()
            XCTAssertTrue((13...17).contains(afterClear))
            jump(to: CGFloat(original) / 18)
            XCTAssertTrue(image.waitForExistence(timeout: 6), "A paused jump back must restore the same authored bitmap.")
            let redrawn = try await waitsForBitmap(drawn: true)
            XCTAssertTrue(redrawn)
            XCTAssertEqual(pausedElapsed(), original, accuracy: 1)
        }

        tapControl(menu)
        tap(app.buttons["Off"].firstMatch, in: app)
        XCTAssertTrue(image.waitForNonExistence(timeout: 5))
        let cleared = try await waitsForBitmap(drawn: false)
        XCTAssertTrue(cleared, "Off must clear the bitmap on the same paused frame.")
        XCTAssertEqual(pausedElapsed(), original, accuracy: environment["MOONFIN_EDITION_PGS_LARGE"] == "1" ? 1 : 0)
        let local = try await receipt("details-receipt")
        XCTAssertTrue(local.offline)
        XCTAssertEqual(local.episodeReads, 0)
        XCTAssertEqual(local.videoReads, 0)
        print("Offline PGS playback used zero item, media or caption requests at the same paused source clock.")
        tapControl(app.playerCloseControl)
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
    }

    @MainActor
    private func waitsForBitmap(drawn: Bool) async throws -> Bool {
        let width = 160, height = 320
        for _ in 0..<20 {
            let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
                let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return false }
                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            XCTAssertTrue(rendered)
            var green = 0, yellow = 0
            for y in 108..<212 {
                for x in 27..<133 {
                    let index = (y * width + x) * 4
                    let r = Int(pixels[index]), g = Int(pixels[index + 1]), b = Int(pixels[index + 2])
                    if g > r + 45, g > b + 15 { green += 1 }
                    if r > 115, g > 115, min(r, g) > b + 55, abs(r - g) < 45 { yellow += 1 }
                }
            }
            if green > 400, drawn ? yellow > 35 : yellow < 8 { return true }
            try await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    @MainActor
    private func openEditionViewer(address: String, environment: [String: String],
                                   additionalArguments: [String] = []) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0", "-resumePlayback", "YES"] + additionalArguments
        app.launch()
        let user = try XCTUnwrap(environment["MOONFIN_EDITION_USER"])
        let password = environment["MOONFIN_EDITION_PASSWORD"] ?? ""
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                               (app.secureTextFields["login.password"], password)] where !value.isEmpty {
            for _ in 0..<28 where !field.isHittable { app.swipeUp(velocity: .fast) }
            tap(field, in: app)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        for _ in 0..<4 where !signIn.isHittable { app.swipeUp() }
        tap(signIn, in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let passwordSave = app.sheets["Save Password?"]
        let postponePasswordSave = passwordSave.buttons["Not Now"]
        if postponePasswordSave.waitForExistence(timeout: 3) {
            postponePasswordSave.tap()
            if !passwordSave.waitForNonExistence(timeout: 2), postponePasswordSave.isHittable {
                postponePasswordSave.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(passwordSave.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        return app
    }

    @MainActor
    func testStockMobileDownloadKeepsExplicitAudioThroughExactRetry() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_MOBILE_AUDIO_"
        guard let address = environment[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let key = environment[prefix + "KEY"], let user = environment[prefix + "USER"] else {
            throw XCTSkip("Run the signed stock iPhone Mobile soundtrack fixture.")
        }
        continueAfterFailure = false
        executionTimeAllowance = 360

        struct Receipt: Decodable {
            struct Movie: Decodable {
                let item: String
                let title: String
                let source: String
                let japanese: Int
            }
            struct Contract: Decodable { let assets: [Movie] }
            struct Transfer: Decodable {
                let item: String
                let source: String?
                let audio: String?
                let width: String?
                let status: Int
                let authorized: Bool
            }
            struct Metadata: Decodable { let item: String; let source: String; let index: Int }
            struct Saved: Decodable { let item: String; let source: String?; let quality: String? }
            let contract: Contract
            let transfers: [Transfer]
            let changedDescriptors: [Metadata]
            let saved: [Saved]
        }

        func fixture(_ mode: String? = nil) async throws -> Receipt {
            var request = URLRequest(url: origin.appending(path: "fixture/mobile-audio" + (mode.map { "/" + $0 } ?? "")))
            request.httpMethod = mode == nil ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func waitForFixture(_ message: String, after predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(65)
            var state = try await fixture()
            while !predicate(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(240))
                state = try await fixture()
            }
            XCTAssertTrue(predicate(state), message)
            return state
        }

        let assets = try await fixture().contract.assets
        XCTAssertEqual(assets.count, 2)
        let selectedMovie = try XCTUnwrap(assets.first)
        let automaticMovie = try XCTUnwrap(assets.last)
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0"]
        app.launch()
        defer { app.terminate() }
        let home = app.navigationBars["Home"]
        if !home.waitForExistence(timeout: 4) {
            let account = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", user + ",")).firstMatch
            tap(account, in: app)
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

        func openMovie(_ movie: Receipt.Movie) {
            selectTab("Search", in: app)
            let search = app.searchFields.firstMatch
            tap(search, in: app)
            let clear = search.buttons["Clear text"].firstMatch
            if clear.isHittable { clear.tap() }
            let entry = search.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5))
            entry.tap()
            if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { entry.tap() }
            search.typeText(movie.title)
            tap(app.buttons["catalog.item." + movie.item].firstMatch, in: app)
            XCTAssertTrue(app.staticTexts["detail.style.nouveau"].waitForExistence(timeout: 8), app.debugDescription)
        }

        func revealQuality() {
            let download = app.buttons["detail.download"].firstMatch
            for _ in 0..<6 where !download.isHittable { app.swipeUp() }
            tap(download, in: app)
        }

        func leaveMovieForDownloads() {
            tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
            let closeSearch = app.navigationBars.buttons["Close"].firstMatch
            if closeSearch.isHittable { closeSearch.tap() }
            selectTab("Downloads", in: app)
        }

        let audio = app.buttons["detail.audio"].firstMatch
        let mobile = app.buttons["Mobile (360p)"].firstMatch
        let alert = app.alerts["Downloads"].firstMatch
        let changed = alert.staticTexts["The selected audio track is unavailable."].firstMatch
        let retry = app.buttons["downloads.retry." + selectedMovie.item].firstMatch
        openMovie(selectedMovie)
        tap(audio, in: app)
        let japanese = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese")).firstMatch
        tap(japanese, in: app)
        XCTAssertTrue(audio.label.contains("Japanese") || (audio.value as? String)?.contains("Japanese") == true, app.debugDescription)

        revealQuality()
        _ = try await fixture("stale")
        tap(mobile, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 12), app.debugDescription)
        let initialRefusal = try await fixture()
        XCTAssertTrue(initialRefusal.transfers.isEmpty && initialRefusal.saved.isEmpty)
        XCTAssertTrue(initialRefusal.changedDescriptors.contains {
            $0.item == selectedMovie.item && $0.source == selectedMovie.source && $0.index == selectedMovie.japanese
        })
        tap(alert.buttons["OK"], in: app)

        _ = try await fixture("fail")
        revealQuality()
        tap(mobile, in: app)
        let failed = try await waitForFixture("The approved exact conversion must reach the simulated temporary failure.") {
            $0.transfers.contains { $0.item == selectedMovie.item && $0.status == 403 }
        }
        XCTAssertTrue(failed.saved.isEmpty)
        XCTAssertTrue(alert.waitForExistence(timeout: 10), app.debugDescription)
        tap(alert.buttons["OK"], in: app)
        leaveMovieForDownloads()
        XCTAssertTrue(retry.waitForExistence(timeout: 10), app.debugDescription)
        let beforeRetry = try await fixture("stale")
        tap(retry, in: app)
        XCTAssertTrue(changed.waitForExistence(timeout: 12), app.debugDescription)
        let staleRetry = try await fixture()
        XCTAssertEqual(staleRetry.transfers.count, failed.transfers.count)
        XCTAssertGreaterThan(staleRetry.changedDescriptors.count, beforeRetry.changedDescriptors.count)
        XCTAssertTrue(staleRetry.saved.isEmpty)
        tap(alert.buttons["OK"], in: app)

        _ = try await fixture("allow")
        tap(retry, in: app)
        let saved = try await waitForFixture("Retry must save the original exact requested soundtrack.") {
            $0.saved.contains { $0.item == selectedMovie.item && $0.source == selectedMovie.source && $0.quality == "mobile360p" }
        }
        let selectedRequests = saved.transfers.filter { $0.item == selectedMovie.item }
        XCTAssertEqual(selectedRequests.map(\.status), [403, 200])
        XCTAssertTrue(selectedRequests.allSatisfy { $0.authorized && $0.source == selectedMovie.source
            && $0.audio == String(selectedMovie.japanese) && $0.width == "640" })

        openMovie(automaticMovie)
        XCTAssertTrue(audio.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(audio.label.contains("Automatic") || (audio.value as? String)?.contains("Automatic") == true, app.debugDescription)
        revealQuality()
        tap(mobile, in: app)
        let complete = try await waitForFixture("The second exact Movie must save with Automatic audio.") {
            $0.saved.contains { $0.item == automaticMovie.item && ($0.source == nil || $0.source == automaticMovie.source) && $0.quality == "mobile360p" }
        }
        let automaticRequests = complete.transfers.filter { $0.item == automaticMovie.item }
        XCTAssertEqual(automaticRequests.count, 1)
        XCTAssertTrue(automaticRequests.allSatisfy { $0.authorized && ($0.source == nil || $0.source == automaticMovie.source)
            && $0.audio == nil && $0.width == "640" && $0.status == 200 })
        leaveMovieForDownloads()
        XCTAssertTrue(app.buttons["downloads.item." + selectedMovie.item].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["downloads.item." + automaticMovie.item].firstMatch.exists)
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let nativeTab = app.tabBars.buttons[name].firstMatch
        let tab = nativeTab.exists ? nativeTab : app.buttons[name].firstMatch
        for _ in 0..<4 where !tab.isHittable { app.swipeDown() }
        tap(tab, in: app)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element.isHittable, app.debugDescription)
        element.tap()
    }
}
#endif
