import Foundation
import XCTest

#if os(iOS)
import UIKit
import Vision

final class LiveTVSeriesRecordingUITests: XCTestCase {
    @MainActor
    func testJellyfinEditsSeriesAndKeepsRecordingActions() async throws {
        try await exercise(provider: "Jellyfin", addressKey: "MOONFIN_JELLYFIN_DVR_URL")
    }

    @MainActor
    func testEmbyEditsSeriesAndPreservesChannelBindings() async throws {
        try await exercise(provider: "Emby", addressKey: "MOONFIN_EMBY_DVR_URL")
    }

    @MainActor
    func testScheduledRecordingsGroupsEligibleTimersAndCancelsOnlyTheConfirmedTimer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_DVR_SCHEDULE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let provider = environment["MOONFIN_LIVE_DVR_SCHEDULE_PROVIDER"] else {
            throw XCTSkip("Run with the authenticated scheduled recordings fixture.")
        }
        continueAfterFailure = false
        let app = signIn(provider: provider, address: address)
        openLiveTV(in: app)
        tap(app.buttons["Scheduled Recordings"])
        XCTAssertTrue(app.navigationBars["Scheduled Recordings"].waitForExistence(timeout: 10))

        func row(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }
        let later = row("Later Today")
        let active = row("Active Now")
        let tomorrow = row("Tomorrow Timer")
        XCTAssertTrue(later.waitForExistence(timeout: 10))
        XCTAssertTrue(active.exists)
        XCTAssertTrue(tomorrow.exists)
        for excluded in ["Cancelled Timer", "Completed Timer", "Failed Timer", "Ended Timer", "Unset Start Timer"] {
            XCTAssertFalse(row(excluded).exists, "Provider-ineligible timer was displayed: \(excluded)")
        }
        let todayHeader = app.staticTexts["Today"]
        let tomorrowHeader = app.staticTexts["Tomorrow"]
        XCTAssertTrue(todayHeader.exists)
        XCTAssertTrue(tomorrowHeader.exists)
        XCTAssertLessThan(todayHeader.frame.midY, later.frame.midY)
        XCTAssertLessThan(later.frame.midY, active.frame.midY)
        XCTAssertLessThan(active.frame.midY, tomorrowHeader.frame.midY)
        XCTAssertLessThan(tomorrowHeader.frame.midY, tomorrow.frame.midY)

        let confirm = app.buttons["Cancel Recording"]
        func enterConfirmation(for timer: XCUIElement) {
            tap(timer)
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        }
        func checkNoWrites() async throws {
            let fixture = try await scheduleFixtureState(at: url)
            XCTAssertTrue(fixture.deleteAttempts.isEmpty)
            XCTAssertTrue(fixture.unexpectedWrites.isEmpty)
        }

        try await checkNoWrites()
        enterConfirmation(for: tomorrow)
        try await changeScheduleFixture(at: url, phase: "changed")
        tap(confirm)
        let error = app.alerts.firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        tap(error.buttons["OK"])
        try await checkNoWrites()

        enterConfirmation(for: tomorrow)
        try await changeScheduleFixture(at: url, phase: "external")
        tap(confirm)
        XCTAssertTrue(tomorrow.waitForNonExistence(timeout: 8))
        try await checkNoWrites()

        enterConfirmation(for: later)
        try await changeScheduleFixture(at: url, phase: "revoked")
        tap(confirm)
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        tap(error.buttons["OK"])
        try await checkNoWrites()

        enterConfirmation(for: later)
        try await changeScheduleFixture(at: url, phase: "valid")
        tap(confirm)
        XCTAssertTrue(later.waitForNonExistence(timeout: 8))
        XCTAssertTrue(active.exists)

        enterConfirmation(for: active)
        try await changeScheduleFixture(at: url, phase: "ambiguous")
        tap(confirm)
        XCTAssertTrue(active.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["No Scheduled Recordings"].waitForExistence(timeout: 8))

        let fixture = try await scheduleFixtureState(at: url)
        XCTAssertEqual(fixture.deleteAttempts, ["scheduled", "active"])
        XCTAssertEqual(fixture.deletions, ["scheduled", "active"])
        XCTAssertEqual(fixture.exactReads.filter { $0 == "scheduled" }, ["scheduled", "scheduled"])
        XCTAssertEqual(fixture.exactReads.filter { $0 == "active" }, ["active", "active"])
        XCTAssertGreaterThanOrEqual(fixture.policyReads, 5)
        XCTAssertGreaterThanOrEqual(fixture.listReads, 1)
        XCTAssertTrue(fixture.invalidReads.isEmpty)
        XCTAssertTrue(fixture.unexpectedWrites.isEmpty)
        XCTAssertTrue(fixture.tunerReads.isEmpty)
    }

    private func changeScheduleFixture(at url: URL, phase: String) async throws {
        var request = URLRequest(url: url.appending(path: "fixture/phase/\(phase)"))
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }

    private func scheduleFixtureState(at url: URL) async throws -> ScheduleFixtureState {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(ScheduleFixtureState.self, from: data)
    }

    private struct ScheduleFixtureState: Decodable {
        let policyReads: Int
        let listReads: Int
        let exactReads: [String]
        let invalidReads: [String]
        let deleteAttempts: [String]
        let deletions: [String]
        let unexpectedWrites: [String]
        let tunerReads: [String]
    }

    @MainActor
    func testUpcomingSavedRecordingsShowsExactAiringsWithoutTuningOrEditingTimers() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_DVR_NEXT_24"] == "YES",
              let address = environment["MOONFIN_DVR_SAVED_SHELVES_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let provider = environment["MOONFIN_DVR_SAVED_SHELVES_PROVIDER"] else {
            throw XCTSkip("Run with the authenticated next 24 hours recordings fixture.")
        }
        continueAfterFailure = false
        func id(_ number: Int) -> String {
            provider == "Emby" ? String(number) : "beef" + String(format: "%028llx", Int64(number))
        }

        let app = signIn(provider: provider, address: address)
        openLiveTV(in: app)
        tap(app.buttons["Recordings"])
        let recordings = app.navigationBars["Recordings"]
        XCTAssertTrue(recordings.waitForExistence(timeout: 10))
        let recent = app.staticTexts["Recent Recordings"]
        XCTAssertTrue(recent.waitForExistence(timeout: 10))
        let upcoming = app.staticTexts["Scheduled in Next 24 Hours"]
        XCTAssertTrue(upcoming.waitForExistence(timeout: 6), "The next 24 hours shelf is missing.")
        let pending = app.buttons["dvr.upcoming." + id(61)]
        let active = app.buttons["dvr.upcoming." + id(62)]
        let timerOnly = app.descendants(matching: .any)["dvr.upcoming." + id(63)].firstMatch
        XCTAssertTrue(pending.exists)
        XCTAssertTrue(active.exists)
        XCTAssertTrue(pending.label.contains("Pending Upcoming Airing"))
        XCTAssertTrue(active.label.contains("Active Upcoming Airing"))
        XCTAssertTrue(timerOnly.exists)
        XCTAssertFalse(app.buttons["dvr.upcoming." + id(63)].exists)
        XCTAssertLessThan(upcoming.frame.midY, pending.frame.midY)
        XCTAssertLessThan(pending.frame.midY, active.frame.midY, "The server's timer order must be preserved.")
        XCTAssertLessThan(active.frame.midY, timerOnly.frame.midY)
        XCTAssertLessThan(timerOnly.frame.midY, recent.frame.midY)
        for number in 64...69 {
            XCTAssertFalse(app.descendants(matching: .any)["dvr.upcoming." + id(number)].firstMatch.exists)
        }

        let before = try await upcomingFixtureState(at: url)
        XCTAssertEqual(before.timerLists, ["valid"])
        XCTAssertTrue(before.timerDetails.isEmpty)
        XCTAssertTrue(before.programDetails.isEmpty)

        let deniedPhases = ["revoked", "timer-replaced", "lineup-revoked", "program-moved", "program-replaced"]
        for phase in deniedPhases {
            try await changeUpcomingFixture(at: url, phase: phase)
            if phase == "revoked" {
                XCTAssertTrue(pending.isHittable)
                pending.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.5)).tap()
            } else {
                tap(pending)
            }
            let denied = app.alerts.firstMatch
            XCTAssertTrue(denied.waitForExistence(timeout: 8), phase)
            XCTAssertFalse(app.navigationBars["Pending Upcoming Airing"].exists)
            tap(denied.buttons["OK"])
        }
        try await changeUpcomingFixture(at: url, phase: "valid")
        for (row, state) in [(pending, "Pending"), (active, "Active")] {
            tap(row)
            let airing = app.navigationBars[state + " Upcoming Airing"]
            XCTAssertTrue(airing.waitForExistence(timeout: 8))
            XCTAssertTrue(app.staticTexts["Confirmed overview for " + state + " Upcoming Timer"].exists)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "DVR Airing Channel")).firstMatch.exists)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Exact episode (S2:E3)")).firstMatch.exists)
            XCTAssertFalse(app.staticTexts["Unverified embedded summary"].exists)
            XCTAssertFalse(app.descendants(matching: .any)["playback-screen"].firstMatch.exists)
            XCTAssertFalse(app.buttons["Cancel Recording"].exists)
            tap(airing.buttons.firstMatch)
            XCTAssertTrue(recordings.waitForExistence(timeout: 8))
            XCTAssertTrue(upcoming.exists)
        }

        tap(app.buttons["All Recordings"])
        let all = app.navigationBars["All Recordings"]
        XCTAssertTrue(all.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Older Channel Recording"].waitForExistence(timeout: 8))
        XCTAssertFalse(upcoming.exists)
        let final = try await upcomingFixtureState(at: url)
        XCTAssertEqual(final.timerLists, ["valid"])
        XCTAssertEqual(final.timerDetails, (deniedPhases + ["valid"]).map {
            .init(id: id(61), phase: $0)
        } + [.init(id: id(62), phase: "valid")])
        XCTAssertEqual(final.programDetails, [
            .init(id: id(81), phase: "program-moved"), .init(id: id(81), phase: "program-replaced"),
            .init(id: id(81), phase: "valid"), .init(id: id(82), phase: "valid"),
        ])
        XCTAssertTrue(final.negotiations.isEmpty)
        XCTAssertTrue(final.streams.isEmpty)
        XCTAssertTrue(final.invalidReads.isEmpty)
        XCTAssertTrue(final.invalidWrites.isEmpty)
    }

    private func changeUpcomingFixture(at url: URL, phase: String) async throws {
        var request = URLRequest(url: url.appending(path: "fixture/upcoming/" + phase))
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }

    private func upcomingFixtureState(at url: URL) async throws -> UpcomingFixtureState {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/saved-state"))
        return try JSONDecoder().decode(UpcomingFixtureState.self, from: data)
    }

    private struct UpcomingFixtureState: Decodable {
        struct Read: Decodable, Equatable {
            let id: String
            let phase: String
        }

        let timerLists: [String]
        let timerDetails: [Read]
        let programDetails: [Read]
        let negotiations: [String]
        let streams: [String]
        let invalidReads: [String]
        let invalidWrites: [String]
    }

    @MainActor
    func testSavedRecordingsDisplaysOnlyAuthorizedTaggedPrimaryArtwork() async throws {
        try await exerciseRecordingArtwork(usesBackdrop: false)
    }

    @MainActor
    func testSavedRecordingsUsesOnlyTheTaggedOwnBackdropWhenThumbHasPriority() async throws {
        try await exerciseRecordingArtwork(usesBackdrop: true)
    }

    @MainActor
    private func exerciseRecordingArtwork(usesBackdrop: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        let fixtureFlag = usesBackdrop ? "MOONFIN_DVR_RECORDING_BACKDROP" : "MOONFIN_DVR_RECORDING_ARTWORK"
        guard environment[fixtureFlag] == "YES",
              let address = environment["MOONFIN_DVR_SAVED_SHELVES_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let provider = environment["MOONFIN_DVR_SAVED_SHELVES_PROVIDER"] else {
            throw XCTSkip("Run with the authenticated recording artwork fixture.")
        }
        continueAfterFailure = false
        func id(_ number: Int) -> String {
            provider == "Emby" ? String(50 + number) : "aaaa000000000000000000000000000\(number)"
        }
        let app = signIn(provider: provider, address: address)
        func artworkState() async throws -> RecordingArtworkFixtureState {
            let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/saved-state"))
            return try JSONDecoder().decode(RecordingArtworkFixtureState.self, from: data)
        }
        func changeArtwork(_ operation: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/recording-image-" + operation))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func awaitArtwork(_ expected: RecordingArtworkFixtureState.Read) async throws {
            for _ in 0..<60 {
                let state = try await artworkState()
                if state.artworkReads.contains(expected) { return }
                try await Task.sleep(for: .milliseconds(150))
            }
            XCTFail("Missing authenticated tagged artwork request for \(expected)")
        }
        func awaitRenderedPrimary(_ row: XCUIElement, color: [UInt8]) async throws {
            for _ in 0..<10 {
                if try recordingArtworkRightEdge(row, in: app, color: color) != nil { return }
                try await Task.sleep(for: .milliseconds(300))
            }
            XCTFail("The recording row never rendered the exact tagged artwork.")
        }

        openLiveTV(in: app)
        tap(app.buttons["Recordings"])
        let recent = app.buttons["Recent Documentary Recording"]
        let movie = app.buttons["Archive Movie Recording"]
        let denied = app.buttons["Revoked Movie Recording"]
        let redirected = app.buttons["Replaced Movie Recording"]
        XCTAssertTrue(recent.waitForExistence(timeout: 10))
        XCTAssertTrue(movie.exists)
        XCTAssertTrue(denied.exists)
        XCTAssertTrue(redirected.exists)
        XCTAssertTrue(app.descendants(matching: .any)["dvr.incomplete.badge." + id(1)].firstMatch.waitForExistence(timeout: 8))

        let kind = usesBackdrop ? "backdrop" : "primary"
        let imageRoute = usesBackdrop ? "Backdrop/0" : "Primary"
        func read(_ number: Int, tag: String, version: Int? = nil) -> RecordingArtworkFixtureState.Read {
            RecordingArtworkFixtureState.Read(id: id(number), tag: tag, route: "/Items/\(id(number))/Images/" + imageRoute,
                                              version: version)
        }
        let original = read(1, tag: "fixture-recording-\(kind)-1", version: 0)
        let reusesTag = usesBackdrop && provider == "Jellyfin"
        let replacement = read(1, tag: reusesTag ? original.tag : "fixture-recording-\(kind)-2", version: 1)
        let deniedArtwork = read(3, tag: "fixture-recording-denied")
        let redirectedArtwork = read(4, tag: "fixture-recording-redirect")
        let firstColor: [UInt8] = [232, 31, 181]
        let secondColor: [UInt8] = [24, 191, 116]
        try await awaitArtwork(original)
        try await awaitArtwork(deniedArtwork)
        try await awaitArtwork(redirectedArtwork)
        try await awaitRenderedPrimary(recent, color: firstColor)
        let before = try await artworkState()
        XCTAssertTrue(before.details.isEmpty)
        XCTAssertTrue(before.negotiations.isEmpty)
        XCTAssertTrue(before.artworkRedirectHits.isEmpty)
        for row in [movie, denied, redirected] {
            XCTAssertNil(try recordingArtworkRightEdge(row, in: app, color: firstColor))
        }

        try await changeArtwork("replace")
        // The iPad test runner waits for List refresh animations before the gesture returns.
        let holdsReplacement = UIDevice.current.userInterfaceIdiom != .pad
        if !holdsReplacement { try await changeArtwork("release") }
        let recordings = app.collectionViews.firstMatch
        let top = recordings.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.26))
        top.press(forDuration: 0.08, thenDragTo: recordings.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.65)))
        try await awaitArtwork(replacement)
        if holdsReplacement {
            XCTAssertNil(try recordingArtworkRightEdge(recent, in: app, color: firstColor),
                         "The previous tag must disappear while its replacement loads.")
            try await changeArtwork("release")
        }
        try await awaitRenderedPrimary(recent, color: secondColor)
        if !holdsReplacement {
            XCTAssertNil(try recordingArtworkRightEdge(recent, in: app, color: firstColor))
        }
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Current authorized tag displayed in Saved Recordings"
        attachment.lifetime = .keepAlways
        add(attachment)
        let band = try recordingRowBand(recent, in: app, screenshot: screenshot)
        let imageEnd = try XCTUnwrap(recordingArtworkRightEdge(in: band, color: secondColor))
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: band.image, options: [:]).perform([text])
        let caption = try XCTUnwrap(text.results?.first {
            $0.topCandidates(1).first?.string.contains("Recent Documentary") == true
        })
        let captionStart = band.viewport.minX + caption.boundingBox.minX * band.viewport.width
        let gap = captionStart - imageEnd
        print("Saved recording \(kind)-to-title gap: \(gap) points")
        XCTAssertGreaterThanOrEqual(gap, 7, "Artwork must leave space before the recording title.")

        tap(app.buttons["All Recordings"])
        let fullShelf = app.navigationBars["All Recordings"]
        XCTAssertTrue(fullShelf.waitForExistence(timeout: 8))
        let older = app.buttons["Older Channel Recording"]
        XCTAssertTrue(older.waitForExistence(timeout: 8))
        XCTAssertNil(try recordingArtworkRightEdge(older, in: app, color: secondColor))
        tap(fullShelf.buttons.firstMatch)
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        try await playSavedRecording(movie, id: id(2), in: app, at: url)

        let final = try await artworkState()
        XCTAssertEqual(Set(final.artworkReads), [original, replacement, deniedArtwork, redirectedArtwork])
        XCTAssertTrue(final.artworkRedirectHits.isEmpty)
        XCTAssertTrue(final.invalidReads.isEmpty)
        XCTAssertTrue(final.invalidWrites.isEmpty)
        XCTAssertEqual(final.details, [id(2), id(2)])
        XCTAssertEqual(final.negotiations, [id(2)])
    }

    @MainActor
    private func recordingArtworkRightEdge(_ row: XCUIElement, in app: XCUIApplication, color: [UInt8]) throws -> CGFloat? {
        try recordingArtworkRightEdge(in: recordingRowBand(row, in: app, screenshot: app.screenshot()), color: color)
    }

    @MainActor
    private func recordingRowBand(_ row: XCUIElement, in app: XCUIApplication, screenshot: XCUIScreenshot) throws
        -> (image: CGImage, viewport: CGRect) {
        let screenshot = try XCTUnwrap(screenshot.image.cgImage)
        let viewport = app.frame
        let frame = row.frame
        let scale = CGFloat(screenshot.height) / viewport.height
        let band = CGRect(x: 0, y: (frame.minY - viewport.minY) * scale,
                          width: CGFloat(screenshot.width), height: frame.height * scale).integral
        return (try XCTUnwrap(screenshot.cropping(to: band)), viewport)
    }

    private func recordingArtworkRightEdge(in band: (image: CGImage, viewport: CGRect), color: [UInt8]) throws -> CGFloat? {
        let width = 160
        let height = 24
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(band.image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let matches = stride(from: 0, to: pixels.count, by: 4).filter { start in
            zip(pixels[start..<start + 3], color).allSatisfy { abs(Int($0) - Int($1)) < 26 }
        }.map { ($0 / 4) % width }
        guard matches.count >= 24, let right = matches.max() else { return nil }
        return band.viewport.minX + CGFloat(right + 1) / CGFloat(width) * band.viewport.width
    }

    private struct RecordingArtworkFixtureState: Decodable {
        struct Read: Decodable, Hashable {
            let id: String
            let tag: String
            let route: String
            let version: Int?
        }

        let artworkReads: [Read]
        let artworkRedirectHits: [String]
        let details: [String]
        let negotiations: [String]
        let invalidReads: [String]
        let invalidWrites: [String]
    }

    @MainActor
    func testSavedRecordingsLoadsRecentAndMoviesAndPlaysOnlyTheExactAuthorizedItem() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_DVR_SAVED_SHELVES_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let provider = environment["MOONFIN_DVR_SAVED_SHELVES_PROVIDER"] else {
            throw XCTSkip("Run with the authenticated saved recordings shelves fixture.")
        }
        continueAfterFailure = false
        let recentID = provider == "Emby" ? "51" : "aaaa0000000000000000000000000001"
        let movieID = provider == "Emby" ? "52" : "aaaa0000000000000000000000000002"
        let refusedID = provider == "Emby" ? "53" : "aaaa0000000000000000000000000003"
        let replacementID = provider == "Emby" ? "54" : "aaaa0000000000000000000000000004"
        let app = signIn(provider: provider, address: address)
        openLiveTV(in: app)
        tap(app.buttons["Recordings"])
        XCTAssertTrue(app.navigationBars["Recordings"].waitForExistence(timeout: 10))

        let recentHeading = app.staticTexts["Recent Recordings"]
        let moviesHeading = app.staticTexts["Movies"]
        let recent = app.buttons["Recent Documentary Recording"]
        let movie = app.buttons["Archive Movie Recording"]
        let older = app.buttons["Older Channel Recording"]
        XCTAssertTrue(recentHeading.waitForExistence(timeout: 8), "The authenticated Recent Recordings shelf is missing.")
        XCTAssertTrue(moviesHeading.waitForExistence(timeout: 8))
        XCTAssertTrue(recent.exists)
        XCTAssertTrue(movie.exists)
        XCTAssertLessThan(recentHeading.frame.midY, recent.frame.midY)
        XCTAssertLessThan(recent.frame.midY, moviesHeading.frame.midY)
        XCTAssertLessThan(moviesHeading.frame.midY, movie.frame.midY)
        XCTAssertFalse(older.exists)
        let badge = app.descendants(matching: .any)["dvr.incomplete.badge." + recentID].firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 8))

        let unopened = try await savedRecordingsFixtureState(at: url)
        XCTAssertEqual(unopened.collections.sorted(), ["kids", "movies", "recent", "series", "sports"])
        XCTAssertTrue(unopened.negotiations.isEmpty)

        let player = app.descendants(matching: .any)["playback-screen"].firstMatch
        for label in ["Revoked Movie Recording", "Replaced Movie Recording"] {
            tap(app.buttons[label])
            let refused = app.alerts.firstMatch
            XCTAssertTrue(refused.waitForExistence(timeout: 8))
            tap(refused.buttons["OK"])
            XCTAssertFalse(player.exists)
        }
        let denied = try await savedRecordingsFixtureState(at: url)
        XCTAssertEqual(denied.details, [refusedID, replacementID])
        XCTAssertTrue(denied.negotiations.isEmpty)
        XCTAssertTrue(denied.streams.isEmpty)

        let movieDetail = try await openSavedRecording(movie, id: movieID, in: app, at: url)
        XCTAssertTrue(app.staticTexts["Exact saved synopsis for Archive Movie Recording"].exists)
        XCTAssertTrue(app.staticTexts["Fixture DVR Channel"].exists)
        XCTAssertTrue(app.staticTexts["Fixture broadcast edition"].exists)

        for phase in ["revoked", "replaced"] {
            try await changeSavedRecordingDetail(at: url, phase: phase)
            tap(app.buttons["dvr.recording.play"])
            let error = app.alerts.firstMatch
            XCTAssertTrue(error.waitForExistence(timeout: 8), phase)
            tap(error.buttons["OK"])
            XCTAssertTrue(movieDetail.exists)
            XCTAssertFalse(player.exists)
            let state = try await savedRecordingsFixtureState(at: url)
            XCTAssertTrue(state.negotiations.isEmpty)
            XCTAssertTrue(state.streams.isEmpty)
        }
        try await changeSavedRecordingDetail(at: url, phase: "valid")
        try await playFromSavedRecordingDetail(movieDetail, id: movieID, in: app, at: url)
        tap(movieDetail.buttons.firstMatch)
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        XCTAssertTrue(moviesHeading.exists)
        XCTAssertTrue(badge.exists)

        let recentDetail = try await openSavedRecording(recent, id: recentID, in: app, at: url)
        XCTAssertTrue(app.staticTexts["Exact saved synopsis for Recent Documentary Recording"].exists)
        XCTAssertTrue(badge.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["dvr.incomplete.options." + recentID].exists)
        tap(recentDetail.buttons.firstMatch)
        XCTAssertTrue(recentHeading.waitForExistence(timeout: 8))
        XCTAssertTrue(badge.exists)

        tap(app.buttons["All Recordings"])
        let all = app.navigationBars["All Recordings"]
        XCTAssertTrue(all.waitForExistence(timeout: 8))
        XCTAssertTrue(older.waitForExistence(timeout: 8))
        let olderID = provider == "Emby" ? "55" : "aaaa0000000000000000000000000005"
        let olderDetail = try await openSavedRecording(older, id: olderID, in: app, at: url)
        XCTAssertTrue(app.staticTexts["Exact saved synopsis for Older Channel Recording"].exists)
        tap(olderDetail.buttons.firstMatch)
        XCTAssertTrue(all.waitForExistence(timeout: 8))
        XCTAssertTrue(older.exists)
        tap(all.buttons.firstMatch)
        XCTAssertTrue(recentHeading.waitForExistence(timeout: 8))
        XCTAssertFalse(older.exists)

        let final = try await savedRecordingsFixtureState(at: url)
        XCTAssertEqual(final.collections.sorted(), ["all", "kids", "movies", "recent", "series", "sports"])
        XCTAssertEqual(final.details, [refusedID, replacementID, movieID, movieID, movieID, movieID, recentID, olderID])
        XCTAssertEqual(final.movieDetailPhases, ["valid", "revoked", "replaced", "valid"])
        XCTAssertTrue(final.incompleteReads.contains([recentID]))
        XCTAssertEqual(final.negotiations, [movieID])
        XCTAssertTrue(final.invalidReads.isEmpty)
        XCTAssertTrue(final.invalidWrites.isEmpty)
    }

    @MainActor
    func testSavedRecordingResumesLatestVerifiedBookmarkAndRestartsFromBeginning() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_DVR_SAVED_RESUME"] == "YES",
              let address = environment["MOONFIN_DVR_SAVED_SHELVES_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let provider = environment["MOONFIN_DVR_SAVED_SHELVES_PROVIDER"] else {
            throw XCTSkip("Run with the authenticated saved recordings bookmark fixture.")
        }
        continueAfterFailure = false
        let resume = environment["MOONFIN_DVR_SAVED_RESUME_DISABLED"] != "YES"
        let id = provider == "Emby" ? "52" : "aaaa0000000000000000000000000002"
        let app = signIn(provider: provider, address: address, extraArguments: ["-resumePlayback", resume ? "YES" : "NO"])
        openLiveTV(in: app)
        tap(app.buttons["Recordings"])
        let movie = app.buttons["Archive Movie Recording"]
        let detail = try await openSavedRecording(movie, id: id, in: app, at: url)
        let play = app.buttons["dvr.recording.play"]
        let restart = app.buttons["dvr.recording.restart"]
        XCTAssertEqual(play.label, resume ? "Resume" : "Play", "The exact viewer bookmark should drive the primary action.")
        XCTAssertEqual(restart.exists, resume)

        if resume {
            try await changeSavedRecordingDetail(at: url, phase: "revoked")
            tap(play)
            let refused = app.alerts.firstMatch
            XCTAssertTrue(refused.waitForExistence(timeout: 8))
            tap(refused.buttons["OK"])
            let denied = try await savedRecordingsFixtureState(at: url)
            XCTAssertTrue(denied.negotiations.isEmpty)
            XCTAssertTrue(denied.streams.isEmpty)
            try await changeSavedRecordingDetail(at: url, phase: "valid")
            var update = URLRequest(url: url.appending(path: "fixture/advance-recorded-bookmark"))
            update.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: update)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        try await playFromSavedRecordingDetail(detail, id: id, in: app, at: url,
                                               minimumProgress: resume ? 160_000_000 : 1_000_000)
        if resume {
            try await playFromSavedRecordingDetail(detail, id: id, in: app, at: url, control: restart)
        }
        let final = try await savedRecordingsFixtureState(at: url)
        XCTAssertEqual(final.details, resume ? [id, id, id, id] : [id, id])
        XCTAssertEqual(final.negotiations, resume ? [id, id] : [id])
        let starts = final.reports.filter { $0.phase == "start" }.map(\.position)
        XCTAssertEqual(starts, resume ? [160_000_000, 0] : [0])
        XCTAssertEqual(final.reports.filter { $0.phase == "stop" }.map(\.id), resume ? [id, id] : [id])
        XCTAssertEqual(Set(final.streams), [id])
        XCTAssertTrue(final.invalidReads.isEmpty)
        XCTAssertTrue(final.invalidWrites.isEmpty)
        tap(detail.buttons.firstMatch)
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
    }

    @MainActor
    func testSavedRecordingDetailsShowsOnlyItsOwnAuthorizedBackdrop() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_DVR_SAVED_DETAIL_HERO"] == "YES",
              let address = environment["MOONFIN_DVR_SAVED_SHELVES_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let provider = environment["MOONFIN_DVR_SAVED_SHELVES_PROVIDER"] else {
            throw XCTSkip("Run with the authenticated Saved Recording Details artwork fixture.")
        }
        continueAfterFailure = false
        func id(_ number: Int) -> String {
            provider == "Emby" ? String(50 + number) : "aaaa000000000000000000000000000\(number)"
        }
        func read(_ number: Int, _ tag: String, version: Int? = nil) -> RecordingArtworkFixtureState.Read {
            let item = id(number)
            return .init(id: item, tag: tag, route: "/Items/\(item)/Images/Backdrop/0", version: version)
        }
        func control(_ path: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/" + path))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        let original = read(2, "fixture-saved-hero-original", version: 0)
        let held = read(2, "fixture-saved-hero-held", version: 1)
        let denied = read(1, "fixture-saved-hero-denied")
        let originalColor: [UInt8] = [232, 31, 181]
        let heldColor: [UInt8] = [24, 191, 116]
        let app = signIn(provider: provider, address: address)
        openLiveTV(in: app)
        tap(app.buttons["Recordings"])
        let movie = app.buttons["Archive Movie Recording"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        let onShelf = try await savedRecordingsFixtureState(at: url)
        XCTAssertTrue(onShelf.heroReads.isEmpty)
        XCTAssertTrue(onShelf.negotiations.isEmpty)

        let first = try await openSavedRecording(movie, id: id(2), in: app, at: url)
        let artwork = try await waitForSavedRecordingsState(at: url) { $0.heroReads.contains(original) }
        XCTAssertTrue(artwork.heroReads.contains(original), "The exact title detail should request its own advertised Backdrop/0 even without a Thumb tag.")
        var frame = XCUIScreen.main.screenshot()
        for _ in 0..<16 where try !hasRecordingHero(in: frame, color: originalColor) {
            try await Task.sleep(for: .milliseconds(150))
            frame = XCUIScreen.main.screenshot()
        }
        XCTAssertTrue(try hasRecordingHero(in: frame, color: originalColor), "The exact recording artwork must fill a visible detail hero.")
        let attachment = XCTAttachment(screenshot: frame)
        attachment.name = "Visible own recording Detail hero"
        attachment.lifetime = .keepAlways
        add(attachment)
        try await playFromSavedRecordingDetail(first, id: id(2), in: app, at: url)
        tap(first.buttons.firstMatch)

        try await control("hold-saved-hero")
        let pending = try await openSavedRecording(movie, id: id(2), in: app, at: url)
        let holding = try await waitForSavedRecordingsState(at: url) { $0.heroReads.contains(held) }
        XCTAssertTrue(holding.heroReads.contains(held))
        XCTAssertFalse(holding.heroCompletions.contains(held.tag))
        XCTAssertFalse(try hasRecordingHero(in: XCUIScreen.main.screenshot(), color: originalColor))
        tap(pending.buttons.firstMatch)

        let recent = app.buttons["Recent Documentary Recording"]
        let recentDetail = try await openSavedRecording(recent, id: id(1), in: app, at: url)
        let denial = try await waitForSavedRecordingsState(at: url) { $0.heroReads.contains(denied) }
        XCTAssertTrue(denial.heroReads.contains(denied))
        try await control("release-saved-hero")
        let released = try await waitForSavedRecordingsState(at: url) { $0.heroCompletions.contains(held.tag) }
        XCTAssertTrue(released.heroCompletions.contains(held.tag))
        XCTAssertTrue(recentDetail.exists)
        XCTAssertTrue(app.staticTexts["Exact saved synopsis for Recent Documentary Recording"].exists)
        for _ in 0..<3 {
            let next = XCUIScreen.main.screenshot()
            XCTAssertFalse(try hasRecordingHero(in: next, color: originalColor))
            XCTAssertFalse(try hasRecordingHero(in: next, color: heldColor))
            try await Task.sleep(for: .milliseconds(250))
        }
        tap(recentDetail.buttons.firstMatch)

        tap(app.buttons["All Recordings"])
        let older = app.buttons["Older Channel Recording"]
        _ = try await openSavedRecording(older, id: id(5), in: app, at: url)
        XCTAssertTrue(app.staticTexts["Exact saved synopsis for Older Channel Recording"].exists)
        let absent = XCUIScreen.main.screenshot()
        XCTAssertFalse(try hasRecordingHero(in: absent, color: originalColor))
        XCTAssertFalse(try hasRecordingHero(in: absent, color: heldColor))
        let final = try await savedRecordingsFixtureState(at: url)
        XCTAssertEqual(Set(final.heroReads), [original, held, denied])
        XCTAssertEqual(final.details, [id(2), id(2), id(2), id(1), id(5)])
        XCTAssertEqual(final.negotiations, [id(2)])
        XCTAssertTrue(final.invalidReads.isEmpty)
        XCTAssertTrue(final.invalidWrites.isEmpty)
    }

    @MainActor
    func testSavedRecordingDetailsChangesOnlyTheExactViewersFavorite() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_DVR_SAVED_FAVORITE"] == "YES",
              let address = environment["MOONFIN_DVR_SAVED_SHELVES_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let provider = environment["MOONFIN_DVR_SAVED_SHELVES_PROVIDER"] else {
            throw XCTSkip("Run with the authenticated Saved Recording Details favorites fixture.")
        }
        continueAfterFailure = false
        let movieID = provider == "Emby" ? "52" : "aaaa0000000000000000000000000002"
        let detailRoute = "/LiveTv/Recordings/" + movieID
        let favoriteRoute = (provider == "Emby" ? "/Users/viewer/FavoriteItems/" : "/UserFavoriteItems/") + movieID
        let app = signIn(provider: provider, address: address)
        openLiveTV(in: app)
        tap(app.buttons["Recordings"])
        let movie = app.buttons["Archive Movie Recording"]
        let detail = try await openSavedRecording(movie, id: movieID, in: app, at: url)
        let favorite = app.buttons["dvr.recording.favorite"]
        let add = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                   "dvr.recording.favorite", "Add to Favorites")).firstMatch
        let remove = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                      "dvr.recording.favorite", "Remove from Favorites")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "The exact saved recording details should offer its viewer's Favorite action.")

        for phase in ["revoked", "replaced"] {
            try await changeSavedRecordingDetail(at: url, phase: phase)
            tap(favorite)
            let alert = app.alerts["Recordings"]
            XCTAssertTrue(alert.waitForExistence(timeout: 8))
            tap(alert.buttons["OK"])
            XCTAssertTrue(add.exists)
        }
        let refused = try await savedRecordingsFixtureState(at: url)
        XCTAssertEqual(refused.movieDetailPhases, ["valid", "revoked", "replaced"])
        XCTAssertTrue(refused.favoriteEvents.filter { $0.method != "GET" }.isEmpty)
        try await changeSavedRecordingDetail(at: url, phase: "valid")

        tap(favorite)
        XCTAssertTrue(remove.waitForExistence(timeout: 8))
        tap(detail.buttons.firstMatch)
        _ = try await openSavedRecording(movie, id: movieID, in: app, at: url)
        XCTAssertTrue(remove.exists)
        tap(favorite)
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        tap(detail.buttons.firstMatch)
        _ = try await openSavedRecording(movie, id: movieID, in: app, at: url)
        XCTAssertTrue(add.exists)

        let final = try await savedRecordingsFixtureState(at: url)
        func event(_ method: String, _ path: String, _ enabled: Bool) -> SavedRecordingsFixtureState.FavoriteEvent {
            .init(method: method, path: path, user: "viewer", enabled: enabled)
        }
        XCTAssertEqual(final.favoriteEvents, [
            event("GET", detailRoute, false),
            event("GET", detailRoute, false), event("POST", favoriteRoute, true), event("GET", detailRoute, true),
            event("GET", detailRoute, true),
            event("GET", detailRoute, true), event("DELETE", favoriteRoute, false), event("GET", detailRoute, false),
            event("GET", detailRoute, false),
        ])
        XCTAssertTrue(final.negotiations.isEmpty)
        XCTAssertTrue(final.streams.isEmpty)
        XCTAssertTrue(final.invalidReads.isEmpty)
        XCTAssertTrue(final.invalidWrites.isEmpty)
    }

    private func hasRecordingHero(in screenshot: XCUIScreenshot, color: [UInt8]) throws -> Bool {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let width = 160
        let height = 240
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let matches = stride(from: 0, to: pixels.count, by: 4).compactMap { start -> (x: Int, y: Int)? in
            guard zip(pixels[start..<start + 3], color).allSatisfy({ abs(Int($0) - Int($1)) < 26 }) else { return nil }
            return ((start / 4) % width, (start / 4) / width)
        }
        return Set(matches.map(\.x)).count >= width / 2 && Set(matches.map(\.y)).count >= height / 10
    }

    @MainActor
    func testSavedRecordingsShowsTypedSeriesSportsAndKidsAndPlaysTheirOwnItems() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_DVR_SAVED_CATEGORIES"] == "YES",
              let address = environment["MOONFIN_DVR_SAVED_SHELVES_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let provider = environment["MOONFIN_DVR_SAVED_SHELVES_PROVIDER"] else {
            throw XCTSkip("Run with the authenticated Series, Sports and Kids recordings fixture.")
        }
        continueAfterFailure = false
        let categories = [
            (heading: "TV Series", title: "Recorded Series Episode", id: provider == "Emby" ? "56" : "aaaa0000000000000000000000000006"),
            (heading: "Sports", title: "Recorded Sports Event", id: provider == "Emby" ? "57" : "aaaa0000000000000000000000000007"),
            (heading: "Kids", title: "Recorded Kids Program", id: provider == "Emby" ? "58" : "aaaa0000000000000000000000000008"),
        ]
        let app = signIn(provider: provider, address: address)
        openLiveTV(in: app)
        tap(app.buttons["Recordings"])
        XCTAssertTrue(app.navigationBars["Recordings"].waitForExistence(timeout: 10))
        let recent = app.staticTexts["Recent Recordings"]
        let series = app.staticTexts["TV Series"]
        let movies = app.staticTexts["Movies"]
        XCTAssertTrue(recent.waitForExistence(timeout: 8))
        XCTAssertTrue(series.waitForExistence(timeout: 8), "The typed TV Series shelf is missing.")
        XCTAssertTrue(movies.exists)
        XCTAssertLessThan(recent.frame.midY, series.frame.midY)
        XCTAssertLessThan(series.frame.midY, movies.frame.midY)

        let before = try await savedRecordingsFixtureState(at: url)
        XCTAssertEqual(before.collections.sorted(), ["kids", "movies", "recent", "series", "sports"])
        XCTAssertTrue(before.details.isEmpty)
        XCTAssertTrue(before.negotiations.isEmpty)
        XCTAssertTrue(before.streams.isEmpty)

        for category in categories {
            let title = app.buttons[category.title]
            for _ in 0..<6 where !title.isHittable { app.swipeUp() }
            let heading = app.staticTexts[category.heading]
            XCTAssertTrue(heading.exists)
            XCTAssertTrue(title.isHittable, app.debugDescription)
            XCTAssertLessThan(heading.frame.midY, title.frame.midY)
            if category.heading == "TV Series" {
                let badge = app.descendants(matching: .any)["dvr.incomplete.badge." + category.id].firstMatch
                XCTAssertTrue(badge.waitForExistence(timeout: 8))
                XCTAssertTrue(app.buttons["dvr.incomplete.options." + category.id].waitForExistence(timeout: 8))
            }
            try await playSavedRecording(title, id: category.id, in: app, at: url)
            XCTAssertTrue(title.waitForExistence(timeout: 8))
        }

        let final = try await savedRecordingsFixtureState(at: url)
        let expected = categories.map(\.id)
        XCTAssertEqual(final.collections.sorted(), ["kids", "movies", "recent", "series", "sports"])
        XCTAssertEqual(final.details, expected.flatMap { [$0, $0] })
        XCTAssertEqual(final.negotiations, expected)
        XCTAssertEqual(final.reports.filter { $0.phase == "stop" }.map(\.id), expected)
        XCTAssertEqual(Set(final.streams), Set(expected))
        XCTAssertTrue(final.invalidReads.isEmpty)
        XCTAssertTrue(final.invalidWrites.isEmpty)
    }

    @MainActor
    private func playSavedRecording(_ title: XCUIElement, id: String, in app: XCUIApplication, at url: URL) async throws {
        let detail = try await openSavedRecording(title, id: id, in: app, at: url)
        try await playFromSavedRecordingDetail(detail, id: id, in: app, at: url)
        tap(detail.buttons.firstMatch)
    }

    @MainActor
    private func openSavedRecording(_ title: XCUIElement, id: String, in app: XCUIApplication, at url: URL) async throws -> XCUIElement {
        let before = try await savedRecordingsFixtureState(at: url)
        let detail = app.navigationBars[title.label]
        tap(title)
        XCTAssertTrue(detail.waitForExistence(timeout: 8), "A saved recording should open its details before playback.")
        XCTAssertTrue(app.buttons["dvr.recording.play"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["playback-screen"].firstMatch.exists)
        let after = try await savedRecordingsFixtureState(at: url)
        XCTAssertEqual(Array(after.details.dropFirst(before.details.count)), [id])
        XCTAssertEqual(after.negotiations, before.negotiations)
        XCTAssertEqual(after.streams, before.streams)
        return detail
    }

    private func changeSavedRecordingDetail(at url: URL, phase: String) async throws {
        var request = URLRequest(url: url.appending(path: "fixture/recorded-detail/" + phase))
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }

    @MainActor
    private func playFromSavedRecordingDetail(
        _ detail: XCUIElement, id: String, in app: XCUIApplication, at url: URL,
        control: XCUIElement? = nil, minimumProgress: Int64 = 1_000_000
    ) async throws {
        let before = try await savedRecordingsFixtureState(at: url)
        let player = app.descendants(matching: .any)["playback-screen"].firstMatch
        tap(control ?? app.buttons["dvr.recording.play"])
        XCTAssertTrue(player.waitForExistence(timeout: 12), app.debugDescription)
        let playing: (SavedRecordingsFixtureState) -> Bool = { state in
            state.reports.dropFirst(before.reports.count).contains {
                $0.phase == "progress" && $0.id == id && ($0.position ?? 0) > minimumProgress
            }
        }
        let playback = try await waitForSavedRecordingsState(at: url, satisfying: playing)
        XCTAssertEqual(Set(playback.streams.dropFirst(before.streams.count)), [id])
        XCTAssertEqual(Array(playback.negotiations.dropFirst(before.negotiations.count)), [id])
        XCTAssertTrue(playing(playback))

        let screen = app.frame
        let closeFrame: CGRect
        if UIDevice.current.userInterfaceIdiom == .pad {
            let close = app.playerCloseControl
            let information = app.buttons["playback.information.open"]
            var visibleFrame: CGRect?
            var capture: XCUIScreenshot?
            func captureTabletClose() -> Bool {
                guard close.exists, information.exists else { return false }
                let frame = close.frame
                let image = XCUIScreen.main.screenshot()
                guard let pixels = image.image.cgImage,
                      app.showsPlaybackControl(in: frame, screenshot: pixels, appBounds: screen),
                      app.showsPlaybackControl(in: information.frame, screenshot: pixels, appBounds: screen) else { return false }
                visibleFrame = frame
                capture = image
                return true
            }
            if !captureTabletClose() {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.42)).tap()
                let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in captureTabletClose() }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 4), .completed, app.debugDescription)
            }
            if let capture {
                let attachment = XCTAttachment(screenshot: capture)
                attachment.name = "Visible iPad recording Close"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            closeFrame = try XCTUnwrap(visibleFrame)
        } else {
            let close = app.revealPlayerCloseControl()
            XCTAssertTrue(close.waitForExistence(timeout: 8))
            closeFrame = close.frame
        }
        XCTAssertTrue(screen.contains(CGPoint(x: closeFrame.midX, y: closeFrame.midY)))
        app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: closeFrame.midX - screen.minX, dy: closeFrame.midY - screen.minY)
        ).tap()
        XCTAssertTrue(player.waitForNonExistence(timeout: 8), app.debugDescription)
        let stopped: (SavedRecordingsFixtureState) -> Bool = { state in
            state.reports.dropFirst(before.reports.count).contains { $0.phase == "stop" && $0.id == id }
        }
        let final = try await waitForSavedRecordingsState(at: url, satisfying: stopped)
        XCTAssertTrue(stopped(final))
        XCTAssertTrue(detail.waitForExistence(timeout: 8), "Closing playback should return to the recording details.")
        XCTAssertTrue(app.buttons["dvr.recording.play"].exists)
    }

    private func savedRecordingsFixtureState(at url: URL) async throws -> SavedRecordingsFixtureState {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/saved-state"))
        return try JSONDecoder().decode(SavedRecordingsFixtureState.self, from: data)
    }

    private func waitForSavedRecordingsState(
        at url: URL, satisfying condition: (SavedRecordingsFixtureState) -> Bool
    ) async throws -> SavedRecordingsFixtureState {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            let state = try await savedRecordingsFixtureState(at: url)
            if condition(state) { return state }
            try await Task.sleep(for: .milliseconds(200))
        }
        return try await savedRecordingsFixtureState(at: url)
    }

    private struct SavedRecordingsFixtureState: Decodable {
        struct Report: Decodable {
            let phase: String
            let id: String
            let position: Int64?
        }
        struct FavoriteEvent: Decodable, Equatable {
            let method: String
            let path: String
            let user: String
            let enabled: Bool
        }
        let collections: [String]
        let details: [String]
        let movieDetailPhases: [String]
        let heroReads: [RecordingArtworkFixtureState.Read]
        let heroCompletions: [String]
        let favoriteEvents: [FavoriteEvent]
        let incompleteReads: [[String]]
        let streams: [String]
        let negotiations: [String]
        let reports: [Report]
        let invalidReads: [String]
        let invalidWrites: [String]
    }

    @MainActor
    private func exercise(provider: String, addressKey: String) async throws {
        guard let address = ProcessInfo.processInfo.environment[addressKey],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated series recording fixture.")
        }
        continueAfterFailure = false
        let app = signIn(provider: provider, address: address)
        editExistingSeries(in: app, provider: provider)

        tap(app.buttons["Existing Series"])
        tap(app.buttons["dvr.series.episodes"])
        XCTAssertTrue(app.buttons["New Episodes Only"].waitForExistence(timeout: 6))
        tap(app.navigationBars.buttons.firstMatch)
        app.swipeUp()
        tap(app.buttons["dvr.series.cancelRecording"])
        tap(app.buttons["Cancel Recording"])
        XCTAssertTrue(app.navigationBars["Series Recordings"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Existing Series"].exists)

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["Fixture Channel"])
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Upcoming Series")).firstMatch)
        tap(app.buttons["Record"])
        XCTAssertTrue(app.staticTexts["Recording Scheduled"].waitForExistence(timeout: 8))
        tap(app.buttons["Record Series"])
        tap(app.buttons["Episodes Not Already Recorded"])
        XCTAssertTrue(app.staticTexts["Series Recording Scheduled"].waitForExistence(timeout: 8))

        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        let state = try JSONDecoder().decode(FixtureState.self, from: data)
        XCTAssertEqual(state.updates, 1)
        XCTAssertEqual(state.deleted, 1)
        XCTAssertEqual(state.singleCreated, 1)
        XCTAssertEqual(state.seriesCreated, 1)
        XCTAssertGreaterThanOrEqual(state.ruleLoads, 3)
    }

    @MainActor
    func testStockJellyfinConfirmsStandaloneSeriesEditAndRefreshesScheduledRecordings() async throws {
        try await verifyStockStandaloneSeriesEdit(onIPad: false)
    }

    @MainActor
    func testStockJellyfinIPadConfirmsExactSeriesEditAcrossRotation() async throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires iPad.") }
        try await verifyStockStandaloneSeriesEdit(onIPad: true)
    }

    @MainActor
    private func verifyStockStandaloneSeriesEdit(onIPad: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_STANDALONE_SERIES_"
        guard let address = environment[prefix + "URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment[prefix + "KEY"] else {
            throw XCTSkip("Run with the ordinary stock Jellyfin standalone Series Recordings fixture.")
        }
        continueAfterFailure = false
        func fixture(_ field: String) throws -> String { try XCTUnwrap(environment[prefix + field]) }
        let rule = try fixture("RULE")
        let title = try fixture("TITLE")
        let neighbor = try fixture("NEIGHBOR")
        let repeated = try fixture("REPEAT")
        let pending = try fixture("NEXT")
        let unrelated = try fixture("OTHER")
        struct Receipt: Decodable {
            struct Event: Decodable {
                let kind: String
                let path: String
                let status: Int
                let authorized: Bool
                let outcome: String?
            }
            let transactions: [Event]
            let playback: [String]
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/series-list"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        let device = XCUIDevice.shared
        if onIPad { device.orientation = .portrait }
        let app = signIn(provider: "Jellyfin", address: address, username: try fixture("USER"), password: try fixture("PASSWORD"))
        defer {
            app.terminate()
            if onIPad { device.orientation = .portrait }
        }
        if onIPad {
            let postpone = app.alerts["Save Password?"].buttons["Not Now"].firstMatch
            if postpone.waitForExistence(timeout: 4) {
                tap(postpone)
                XCTAssertTrue(postpone.waitForNonExistence(timeout: 8), app.debugDescription)
            }
        }
        openLiveTV(in: app, usingLibrariesToolbar: true)
        func openScheduled() {
            tap(app.buttons["Scheduled Recordings"].firstMatch)
            XCTAssertTrue(app.navigationBars["Scheduled Recordings"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.buttons["liveTV.schedule.\(pending)"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.buttons["liveTV.schedule.\(unrelated)"].firstMatch.exists, app.debugDescription)
        }
        func openTargetRule() {
            tap(app.buttons["dvr.series.rule.\(rule)"].firstMatch)
            XCTAssertTrue(app.navigationBars["Series Settings"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.buttons["dvr.series.episodes"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        }
        func back(from title: String) {
            let buttons = app.navigationBars[title].buttons
            tap(onIPad ? buttons["BackButton"].firstMatch : buttons.firstMatch)
        }
        func assertShowsSelection(_ label: String, in picker: XCUIElement) {
            XCTAssertTrue(picker.value as? String == label || picker.label.contains(label)
                          || picker.staticTexts[label].exists, picker.debugDescription)
        }

        openScheduled()
        XCTAssertTrue(app.buttons["liveTV.schedule.\(repeated)"].firstMatch.exists, app.debugDescription)
        back(from: "Scheduled Recordings")
        tap(app.buttons["Series Recordings"].firstMatch)
        let neighborRule = app.buttons[neighbor].firstMatch
        XCTAssertTrue(neighborRule.waitForExistence(timeout: 8), app.debugDescription)
        openTargetRule()
        XCTAssertTrue(app.staticTexts[title].firstMatch.exists, app.debugDescription)
        let episodes = app.buttons["dvr.series.episodes"].firstMatch
        if onIPad {
            tap(episodes)
            tap(app.buttons["New Episodes Only"].firstMatch)
            back(from: "Series Settings")
            XCTAssertTrue(neighborRule.waitForExistence(timeout: 8), app.debugDescription)
            let dismissed = try await receipt()
            XCTAssertTrue(dismissed.transactions.allSatisfy { $0.kind != "write" })
            openTargetRule()
            assertShowsSelection("All Episodes", in: episodes)
        }
        tap(episodes)
        tap(app.buttons["New Episodes Only"].firstMatch)
        let padding = app.buttons["dvr.series.postPadding"].firstMatch
        reveal(padding, in: app)
        tap(padding)
        tap(app.buttons["2 minutes"].firstMatch)
        let save = app.buttons["dvr.series.save"].firstMatch
        if onIPad {
            let narrow = app.frame
            XCTAssertLessThan(narrow.width, narrow.height)
            device.orientation = .landscapeLeft
            let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.frame.width > narrow.width && app.navigationBars["Series Settings"].exists
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 12), .completed, app.debugDescription)
            print("iPad Series Settings portrait \(narrow), landscape \(app.frame)")
            XCTAssertTrue(app.staticTexts[title].firstMatch.exists, app.debugDescription)
            assertShowsSelection("New Episodes Only", in: episodes)
            reveal(padding, in: app)
            assertShowsSelection("2 minutes", in: padding)
        }
        XCTAssertTrue(save.isEnabled, app.debugDescription)
        tap(save)

        let problem = app.alerts["Series Recording"].firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(problem.staticTexts["The server hasn’t confirmed the updated series settings."].exists)
        XCTAssertTrue(app.navigationBars["Series Settings"].firstMatch.exists)
        let unconfirmed = try await receipt()
        XCTAssertEqual(unconfirmed.transactions.filter { $0.kind == "write" }.map(\.outcome), ["acknowledged-only"])
        XCTAssertFalse(app.staticTexts["Series recording updated"].firstMatch.exists)
        tap(problem.buttons["OK"].firstMatch)
        if onIPad {
            assertShowsSelection("New Episodes Only", in: episodes)
            assertShowsSelection("2 minutes", in: padding)
        }

        tap(save)
        let seriesList = app.navigationBars["Series Recordings"].firstMatch
        XCTAssertTrue(seriesList.waitForExistence(timeout: 8), app.debugDescription)
        let notice = app.staticTexts["Series recording updated"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons[neighbor].firstMatch.exists)
        let deadline = ContinuousClock.now + .seconds(8)
        var confirmed = try await receipt()
        while let mutation = confirmed.transactions.lastIndex(where: { $0.kind == "write" }),
              !confirmed.transactions.dropFirst(mutation + 1).contains(where: { $0.kind == "series-list" }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(150))
            confirmed = try await receipt()
        }
        let writes = confirmed.transactions.enumerated().filter { $0.element.kind == "write" }
        XCTAssertEqual(writes.map(\.element.outcome), ["acknowledged-only", "stock"])
        XCTAssertTrue(writes.allSatisfy { $0.element.status == 204 && $0.element.authorized && $0.element.path.hasSuffix("/\(rule)") })
        let result = try XCTUnwrap(writes.last?.offset)
        let readback = Array(confirmed.transactions.dropFirst(result + 1))
        let exactRule = try XCTUnwrap(readback.firstIndex { $0.kind == "rule" && $0.status == 200 && $0.authorized })
        let schedule = try XCTUnwrap(readback.firstIndex { $0.kind == "timer-list" && $0.status == 200 && $0.authorized })
        XCTAssertLessThan(exactRule, schedule)
        XCTAssertTrue(readback.contains { $0.kind == "series-list" && $0.status == 200 && $0.authorized })

        openTargetRule()
        assertShowsSelection("New Episodes Only", in: episodes)
        reveal(padding, in: app)
        assertShowsSelection("2 minutes", in: padding)
        back(from: "Series Settings")
        back(from: "Series Recordings")
        openScheduled()
        XCTAssertFalse(app.buttons["liveTV.schedule.\(repeated)"].firstMatch.exists)
        let final = try await receipt()
        XCTAssertTrue(final.playback.isEmpty)
        XCTAssertEqual(final.transactions.filter { $0.kind == "write" }.count, 2)
    }

    @MainActor
    private func signIn(provider: String, address: String, extraArguments: [String] = [],
                        username: String = "viewer", password: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"] + extraArguments
        app.launch()
        for (field, text) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username)] {
            reveal(field, in: app)
            tap(field)
            field.typeText(text)
            if field.identifier == "login.address", provider == "Emby" {
                let providerPicker = app.buttons["login.type"]
                reveal(providerPicker, in: app)
                tap(providerPicker)
                tap(app.buttons["Emby"])
            }
        }
        if let password {
            let input = app.secureTextFields["login.password"].firstMatch
            reveal(input, in: app)
            tap(input)
            input.typeText(password)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        return app
    }

    @MainActor
    private func openLiveTV(in app: XCUIApplication, usingLibrariesToolbar: Bool = false) {
        let tabBarLibraries = app.tabBars.buttons["Libraries"]
        let libraries = tabBarLibraries.exists ? tabBarLibraries : app.buttons["rectangle.stack"].firstMatch
        let liveTV = usingLibrariesToolbar ? app.navigationBars["Libraries"].buttons["Live TV"] : app.buttons["Live TV"]
        XCTAssertTrue(libraries.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<3 {
            if liveTV.exists { break }
            if !libraries.isHittable { app.swipeDown() }
            libraries.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        if !liveTV.exists {
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        tap(liveTV)
    }

    @MainActor
    private func editExistingSeries(in app: XCUIApplication, provider: String) {
        openLiveTV(in: app)
        tap(app.buttons["Series Recordings"])
        tap(app.buttons["Existing Series"])
        XCTAssertTrue(app.navigationBars["Series Settings"].waitForExistence(timeout: 6))

        let save = app.buttons["dvr.series.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 6))
        XCTAssertFalse(save.isEnabled)
        tap(app.buttons["dvr.series.episodes"])
        XCTAssertTrue(app.buttons["Episodes Not Already Recorded"].waitForExistence(timeout: 6), app.debugDescription)
        tap(app.buttons["New Episodes Only"])
        XCTAssertTrue(save.isEnabled)
        if provider == "Jellyfin" {
            let anyChannel = app.switches["dvr.series.anyChannel"]
            XCTAssertTrue(anyChannel.waitForExistence(timeout: 8))
            let control = anyChannel.switches.firstMatch
            if control.exists {
                control.tap()
            } else {
                anyChannel.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            }
            XCTAssertEqual(anyChannel.value as? String, "1")
        } else {
            XCTAssertFalse(app.switches["dvr.series.anyChannel"].exists)
        }
        tap(app.buttons["dvr.series.prePadding"])
        tap(app.buttons["1 minute"])
        tap(app.buttons["dvr.series.keep"])
        tap(app.buttons["10"])
        tap(save)
        XCTAssertTrue(app.navigationBars["Series Recordings"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<30 {
            if element.isHittable { return }
            app.swipeUp()
        }
    }

    private struct FixtureState: Decodable {
        let updates: Int
        let deleted: Int
        let singleCreated: Int
        let seriesCreated: Int
        let ruleLoads: Int
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }
}
#endif
