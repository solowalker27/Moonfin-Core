import Foundation
import XCTest

#if os(iOS)
import UIKit
import Vision

final class NativeMediaTrackUITests: XCTestCase {
    @MainActor
    func testGoogleCastNegotiatesAndControlsTheExplicitReceiver() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_TEST_CHROMECAST"] == "1",
              let address = ProcessInfo.processInfo.environment["MOONFIN_NATIVE_TRACK_FIXTURE_URL"],
              let fixture = URL(string: address), fixture.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the isolated Chromecast sender fixture.")
        }
        let app = try openFixtureTitle(castFixture: fixture)
        tap(app.buttons["detail.play"], in: app)
        let cast = app.buttons["playback.googleCast"]
        if !cast.waitForExistence(timeout: 5) || !cast.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(cast.waitForExistence(timeout: 10), "The native player needs a Chromecast destination.")
        tap(cast, in: app)
        let selected = app.buttons["cast.receiver.fixture-receiver"]
        XCTAssertTrue(selected.waitForExistence(timeout: 10), app.debugDescription)

        struct Receipt: Decodable {
            struct Load: Decodable {
                let receiver: String
                let contentType: String
                let position: Double
                let sawPlayableStream: Bool
            }
            struct Sound: Decodable, Equatable {
                let receiver: String
                let volume: Double?
                let muted: Bool?
            }
            struct PlaybackReport: Decodable {
                let session: String
                let event: String
                let paused: Bool
            }
            let castNegotiations: Int
            let loads: [Load]
            let commands: [String]
            let sound: [Sound]
            let playbackReports: [PlaybackReport]
        }
        func receipt() async throws -> Receipt {
            let (bytes, _) = try await URLSession.shared.data(from: fixture.appendingPathComponent("fixture/cast-receipt"))
            return try JSONDecoder().decode(Receipt.self, from: bytes)
        }
        let beforeSelection = try await receipt()
        XCTAssertEqual(beforeSelection.castNegotiations, 0)
        XCTAssertTrue(beforeSelection.loads.isEmpty)
        XCTAssertTrue(beforeSelection.sound.isEmpty)
        tap(selected, in: app)
        XCTAssertTrue(app.staticTexts["Casting to Fixture Receiver"].waitForExistence(timeout: 12), app.debugDescription)
        let loaded = try await receipt()
        XCTAssertEqual(loaded.castNegotiations, 1)
        let load = try XCTUnwrap(loaded.loads.first)
        XCTAssertEqual(load.receiver, "fixture-receiver")
        XCTAssertEqual(load.contentType, "video/mp4")
        XCTAssertGreaterThanOrEqual(load.position, 0)
        XCTAssertTrue(load.sawPlayableStream)

        tap(app.buttons["Done"], in: app)
        let castingCover = app.staticTexts["cast.cover.receiver"]
        XCTAssertTrue(castingCover.waitForExistence(timeout: 8), "The receiver must own playback after the chooser closes.")
        XCTAssertEqual(castingCover.label, "Casting to Fixture Receiver")
        XCTAssertFalse(app.playerCloseControl.exists)
        XCTAssertFalse(app.buttons["Play/Pause"].exists)
        tap(app.buttons["cast.cover.controls"], in: app)

        let volume = app.sliders["cast.volume"]
        let percentage = app.staticTexts["cast.volume.value"]
        let mute = app.buttons["cast.mute"]
        XCTAssertTrue(volume.waitForExistence(timeout: 8), "The active Chromecast needs a native device volume control.")
        XCTAssertEqual(percentage.label, "40%")
        XCTAssertEqual(mute.label, "Mute Receiver")
        volume.adjust(toNormalizedSliderPosition: 1)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "100%"), object: percentage)
        let change = XCTWaiter.wait(for: [changed], timeout: 8)
        let adjusted = try await receipt()
        XCTAssertEqual(change, .completed, "Volume label: \(percentage.label), receiver commands: \(adjusted.sound)")
        let selectedVolume = try XCTUnwrap(adjusted.sound.first?.volume)
        XCTAssertEqual(selectedVolume, 1)
        let selectedPercentage = selectedVolume.formatted(.percent.precision(.fractionLength(0)))
        XCTAssertEqual(percentage.label, selectedPercentage)
        tap(mute, in: app)
        let muted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Unmute Receiver"), object: mute)
        XCTAssertEqual(XCTWaiter.wait(for: [muted], timeout: 8), .completed)
        XCTAssertEqual(percentage.label, selectedPercentage)
        tap(mute, in: app)
        let unmuted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Mute Receiver"), object: mute)
        XCTAssertEqual(XCTWaiter.wait(for: [unmuted], timeout: 8), .completed)
        XCTAssertEqual(percentage.label, selectedPercentage)

        tap(app.buttons["cast.pause"], in: app)
        tap(app.buttons["cast.play"], in: app)
        tap(app.buttons["cast.forward"], in: app)
        tap(app.buttons["cast.stop"], in: app)
        XCTAssertTrue(selected.waitForExistence(timeout: 10))
        tap(app.buttons["Done"], in: app)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(castingCover.exists)
        let stopped = try await receipt()
        XCTAssertEqual(stopped.loads.count, 1)
        XCTAssertEqual(stopped.commands, ["pause", "play", "seek", "stop"])
        XCTAssertEqual(stopped.playbackReports.filter { $0.event == "start" }.map(\.session), ["native-track-session"])
        XCTAssertTrue(stopped.playbackReports.allSatisfy { $0.session == "native-track-session" && $0.event != "stop" })
        XCTAssertTrue(try XCTUnwrap(stopped.playbackReports.last).paused)
        XCTAssertEqual(stopped.sound, [
            .init(receiver: "fixture-receiver", volume: selectedVolume, muted: nil),
            .init(receiver: "fixture-receiver", volume: nil, muted: true),
            .init(receiver: "fixture-receiver", volume: nil, muted: false),
        ])
    }

    @MainActor
    func testChoosesTracksFromNativePlayerMenus() throws {
        let app = try openFixtureTitle()
        tap(app.buttons["detail.play"], in: app)

        let audio = app.buttons["playback.audioTracks"]
        XCTAssertTrue(audio.waitForExistence(timeout: 12))
        audio.tap()
        let japanese = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese")).firstMatch
        XCTAssertTrue(japanese.waitForExistence(timeout: 6))
        japanese.tap()
        XCTAssertTrue(awaitSelection(on: audio, containing: "Japanese"))

        let subtitle = app.buttons["playback.externalSubtitles"]
        XCTAssertTrue(subtitle.waitForExistence(timeout: 8))
        subtitle.tap()
        let french = app.buttons["French"]
        XCTAssertTrue(french.waitForExistence(timeout: 6))
        french.tap()
        XCTAssertTrue(awaitSelection(on: subtitle, containing: "French"))
        subtitle.tap()
        app.buttons["Off"].tap()
        XCTAssertTrue(awaitSelection(on: subtitle, containing: "Off"))

        let close = app.playerCloseControl
        XCTAssertTrue(close.isHittable)
        close.tap()
        let details = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: app.buttons["detail.play"])
        XCTAssertEqual(XCTWaiter.wait(for: [details], timeout: 4), .completed,
                       "One tap on Moonfin’s Close must return to the same details after the subtitle menu.")
    }

    @MainActor
    func testPlaybackInfoDistinguishesTheJellyfinServerStreamFromOfferedCodecs() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_PLAYBACK_INFO_FIXTURE"] == "1",
              let address = ProcessInfo.processInfo.environment["MOONFIN_NATIVE_TRACK_FIXTURE_URL"],
              let fixture = URL(string: address), fixture.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local Jellyfin playback information fixture enabled.")
        }
        let app = try openFixtureTitle()
        tap(app.buttons["detail.play"], in: app)
        let info = app.buttons["playback.information.open"]
        if !info.waitForExistence(timeout: 3) || !info.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        tap(info, in: app)
        XCTAssertTrue(app.navigationBars["Playback Info"].waitForExistence(timeout: 8))
        let rows = app.descendants(matching: .any)
        let method = rows["playback.information.method"].firstMatch
        XCTAssertTrue(method.waitForExistence(timeout: 8))
        XCTAssertEqual(method.value as? String, "Server Stream", "A Jellyfin HLS route does not prove that either track was encoded.")
        let offeredVideo = rows["playback.information.outputVideoCodec"].firstMatch
        let offeredAudio = rows["playback.information.outputAudioCodec"].firstMatch
        for _ in 0..<4 where !offeredAudio.exists { app.swipeUp() }
        XCTAssertEqual(offeredVideo.label, "Offered Video Codecs")
        XCTAssertEqual(offeredVideo.value as? String, "H.264, HEVC")
        XCTAssertEqual(offeredAudio.label, "Offered Audio Codecs")
        XCTAssertEqual(offeredAudio.value as? String, "Dolby Digital Plus, AAC")
        XCTAssertFalse(rows["playback.information.observedVideoCodec"].exists)
        XCTAssertFalse(rows["playback.information.observedAudioCodec"].exists)

        struct Receipt: Decodable {
            let manifestReads: Int
            let sessionReads: Int
        }
        let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("fixture/playback-information"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertGreaterThan(receipt.manifestReads, 0)
        XCTAssertEqual(receipt.sessionReads, 0)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Playback Info"].waitForNonExistence(timeout: 8))
    }

    @MainActor
    func testPlaybackInfoShowsMixedDeliveredTracksWithoutListingJellyfinSessions() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_PLAYBACK_INFO_PROGRESSIVE_FIXTURE"] == "1",
              let address = ProcessInfo.processInfo.environment["MOONFIN_NATIVE_TRACK_FIXTURE_URL"],
              let fixture = URL(string: address), fixture.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local progressive Jellyfin playback information fixture enabled.")
        }
        let app = try openFixtureTitle()
        tap(app.buttons["detail.play"], in: app)
        let info = app.buttons["playback.information.open"]
        if !info.waitForExistence(timeout: 3) || !info.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        tap(info, in: app)
        XCTAssertTrue(app.navigationBars["Playback Info"].waitForExistence(timeout: 8))
        let rows = app.descendants(matching: .any)
        func row(_ id: String) -> XCUIElement { rows["playback.information.\(id)"].firstMatch }
        XCTAssertEqual(row("method").value as? String, "Transcoding")
        XCTAssertEqual(row("videoCodec").value as? String, "HEVC")
        for _ in 0..<6 where !row("observedAudioChannels").isHittable { app.swipeUp() }
        XCTAssertTrue(row("observedAudioChannels").waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(row("observedVideoCodec").value as? String, "HEVC")
        XCTAssertEqual(row("observedAudioCodec").value as? String, "AAC (from Dolby TrueHD)")
        XCTAssertEqual(row("observedAudioChannels").value as? String, "2 channels (from 6)")
        for _ in 0..<6 where !row("requestedAudioProcessing").isHittable { app.swipeUp() }
        XCTAssertEqual(row("requestedVideoProcessing").value as? String, "Stream copy requested")
        XCTAssertEqual(row("requestedAudioProcessing").value as? String, "Encoding requested")

        struct Receipt: Decodable {
            let mediaReads: Int
            let sessionReads: Int
        }
        let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("fixture/playback-information"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertGreaterThan(receipt.mediaReads, 0)
        XCTAssertEqual(receipt.sessionReads, 0)
    }

    @MainActor
    func testPlexPremiereOffersTranscodingBeforeASelectedMKVCaptionSavesPreferences() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_PLEX_PREPLAY_SUBRIP"] == "1",
              let fixture = environment["MOONFIN_PLEX_HOME_ACTIVITY_URL"].flatMap(URL.init(string:)),
              fixture.scheme == "http", fixture.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Plex MKV preflight fixture and seeded profile.")
        }
        struct Receipt: Decodable {
            let parts: [String]
            let captions: [Int]
            let writes: [String]
            let decisions: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: fixture.appending(path: "fixture/preplay-captions"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func verifyUntouched() async throws {
            let state = try await receipt()
            XCTAssertTrue(state.parts.isEmpty)
            XCTAssertTrue(state.captions.isEmpty)
            XCTAssertTrue(state.writes.isEmpty)
            XCTAssertTrue(state.decisions.isEmpty)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let profile = "plex|\(fixture.absoluteString)|plex-activity-viewer"
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", profile, "-alwaysAuthenticateSavedProfiles", "NO",
                               "-mergeOpenServerLibraries", "NO", "-maximumBitrate", "0", "-resumePlayback", "YES"]
        app.launch()
        tap(destination("Settings", in: app), in: app)
        tap(app.descendants(matching: .any)["settings.detailStyle"].firstMatch, in: app)
        tap(app.buttons["settings.detailStyle.style.premiere"], in: app)
        tap(destination("Home", in: app), in: app)
        tap(app.buttons["catalog.item.41"].firstMatch, in: app)
        let version = app.descendants(matching: .any)["detail.premiere.version"].firstMatch
        let subtitles = app.descendants(matching: .any)["detail.premiere.subtitles"].firstMatch
        choose("1080", from: version, in: app)
        tap(subtitles, in: app)
        XCTAssertTrue(app.buttons["Alternate French"].exists)
        XCTAssertTrue(app.buttons["Off"].exists)
        XCTAssertTrue(app.buttons["Embedded French (Plex Transcoding)"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "VobSub French")).firstMatch.exists)
        let pgs = app.buttons["PGS French (Plex Transcoding)"].firstMatch
        XCTAssertTrue(pgs.waitForExistence(timeout: 5), "Premiere should distinguish server-rendered PGS captions.")
        tap(pgs, in: app)
        try await verifyUntouched()

        let play = app.buttons["detail.play"]
        for _ in 0..<8 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        let prompt = app.alerts["Playback Unavailable"]
        XCTAssertTrue(prompt.buttons["Try Plex Transcoding"].waitForExistence(timeout: 10))
        try await verifyUntouched()
        prompt.buttons["Close Player"].tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 10))
        try await verifyUntouched()
    }

    @MainActor
    func testPlexPremiereRendersTheSelectedEmbeddedCaptionWithTheExactAudioAndResume() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_PLEX_PREPLAY_EMBEDDED"] == "1",
              let input = ProcessInfo.processInfo.environment["MOONFIN_PLEX_HOME_ACTIVITY_URL"],
              let fixture = URL(string: input), fixture.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Plex embedded caption fixture and seeded simulator profile.")
        }
        struct Receipt: Decodable {
            let parts: [String]
            let captions: [Int]
            let writes: [String]
            let playing: [String: Int]
            let unauthorized: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: fixture.appendingPathComponent("fixture/preplay-captions"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let profile = "plex|\(fixture.absoluteString)|plex-activity-viewer"
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", profile, "-alwaysAuthenticateSavedProfiles", "NO",
                               "-mergeOpenServerLibraries", "NO", "-maximumBitrate", "0", "-resumePlayback", "YES"]
        app.launch()
        tap(destination("Settings", in: app), in: app)
        tap(app.descendants(matching: .any)["settings.detailStyle"].firstMatch, in: app)
        tap(app.buttons["settings.detailStyle.style.premiere"], in: app)
        tap(destination("Home", in: app), in: app)
        tap(app.buttons["catalog.item.41"].firstMatch, in: app)
        let version = app.descendants(matching: .any)["detail.premiere.version"].firstMatch
        let subtitles = app.descendants(matching: .any)["detail.premiere.subtitles"].firstMatch
        let audio = app.descendants(matching: .any)["detail.premiere.audio"].firstMatch
        choose("720", from: version, in: app)
        tap(subtitles, in: app)
        XCTAssertTrue(app.buttons["Standard English"].exists)
        XCTAssertFalse(app.buttons["Duplicate English A"].exists)
        XCTAssertFalse(app.buttons["Duplicate English B"].exists)
        tap(app.buttons["Automatic"], in: app)
        choose("1080", from: version, in: app)
        tap(subtitles, in: app)
        XCTAssertTrue(app.buttons["Alternate French"].exists)
        XCTAssertTrue(app.buttons["Off"].exists)
        XCTAssertFalse(app.buttons["Bitmap French"].exists)
        let french = app.buttons["Embedded French"].firstMatch
        try XCTUnwrap(french.waitForExistence(timeout: 8) ? french : nil, "Missing exact Plex embedded caption choice").tap()
        choose("Alternate Japanese", from: audio, in: app)
        let draft = try await receipt()
        XCTAssertTrue(draft.parts.isEmpty)
        XCTAssertTrue(draft.captions.isEmpty)
        XCTAssertTrue(draft.writes.isEmpty)

        let play = app.buttons["detail.play"]
        for _ in 0..<8 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        let playerAudio = app.buttons["playback.audioTracks"]
        XCTAssertTrue(playerAudio.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(awaitSelection(on: playerAudio, containing: "Japanese"))
        let active = try await receipt()
        XCTAssertEqual(Double(try XCTUnwrap(active.playing["41"])), 17_000, accuracy: 2_500)
        let deadline = ContinuousClock.now + .seconds(7)
        var texts: [String] = []
        while ContinuousClock.now < deadline {
            let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            let reader = VNRecognizeTextRequest()
            reader.recognitionLanguages = ["en-US", "fr-FR"]
            try VNImageRequestHandler(cgImage: image).perform([reader])
            texts = (reader.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            if texts.contains(where: { $0.localizedCaseInsensitiveContains("Bonjour") }) { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(texts.contains(where: { $0.localizedCaseInsensitiveContains("Bonjour") }), "Missing native rendered cue: \(texts)")
        XCTAssertFalse(texts.contains(where: { $0.localizedCaseInsensitiveContains("English embedded caption") }))
        let result = try await receipt()
        XCTAssertEqual(Set(result.parts), ["420"])
        XCTAssertTrue(result.captions.isEmpty)
        XCTAssertTrue(result.writes.isEmpty)
        XCTAssertTrue(result.unauthorized.isEmpty)
        let close = app.playerCloseControl
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.42)).tap() }
        tap(close, in: app)
    }

    @MainActor
    func testPlexPremiereChoosesLocalAudioOnTheResumedSplitFile() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_PLEX_PREPLAY_SPLIT_AUDIO"] == "1",
              let fixture = environment["MOONFIN_PLEX_HOME_ACTIVITY_URL"].flatMap(URL.init(string:)),
              fixture.scheme == "http", fixture.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Plex split-audio fixture and seeded simulator profile.")
        }
        struct Receipt: Decodable {
            let parts: [String]
            let captions: [Int]
            let writes: [String]
            let decisions: [String]
            let unauthorized: [String]
            let playing: [String: Int]
        }
        func receipt() async throws -> Receipt {
            let data = try await URLSession.shared.data(from: fixture.appending(path: "fixture/preplay-captions")).0
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let profile = "plex|\(fixture.absoluteString)|plex-activity-viewer"
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", profile, "-alwaysAuthenticateSavedProfiles", "NO",
                               "-mergeOpenServerLibraries", "NO", "-maximumBitrate", "0", "-resumePlayback", "YES"]
        app.launch()
        tap(destination("Settings", in: app), in: app)
        tap(app.descendants(matching: .any)["settings.detailStyle"].firstMatch, in: app)
        tap(app.buttons["settings.detailStyle.style.premiere"], in: app)
        tap(destination("Home", in: app), in: app)
        tap(app.buttons["catalog.item.41"].firstMatch, in: app)
        let version = app.descendants(matching: .any)["detail.premiere.version"].firstMatch
        let audio = app.descendants(matching: .any)["detail.premiere.audio"].firstMatch
        choose("1080", from: version, in: app)
        XCTAssertFalse(app.descendants(matching: .any)["detail.premiere.subtitles"].firstMatch.exists)
        choose("Alternate Japanese", from: audio, in: app)
        let draft = try await receipt()
        XCTAssertTrue(draft.writes.isEmpty)
        XCTAssertTrue(draft.parts.isEmpty)

        let play = app.buttons["detail.play"]
        for _ in 0..<8 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        let playerAudio = app.buttons["playback.audioTracks"]
        XCTAssertTrue(playerAudio.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(awaitSelection(on: playerAudio, containing: "Japanese"))
        let result = try await receipt()
        XCTAssertEqual(Set(result.parts), ["425"])
        XCTAssertEqual(Double(try XCTUnwrap(result.playing["41"])), 17_000, accuracy: 2_000)
        XCTAssertTrue(result.writes.isEmpty)
        XCTAssertTrue(result.decisions.isEmpty)
        XCTAssertTrue(result.captions.isEmpty)
        XCTAssertTrue(result.unauthorized.isEmpty)
        let close = app.playerCloseControl
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.42)).tap() }
        tap(close, in: app)
    }

    @MainActor
    func testPlexPremiereAppliesTheSelectedEditionsActualAudioAndKeepsTheLocalCaption() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_PLEX_PREPLAY_AUDIO"] == "1",
              let input = ProcessInfo.processInfo.environment["MOONFIN_PLEX_HOME_ACTIVITY_URL"],
              let fixture = URL(string: input), fixture.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Plex pre-play audio fixture and seeded simulator profile.")
        }
        struct Receipt: Decodable {
            let parts: [String]
            let captions: [Int]
            let writes: [String]
            let playing: [String: Int]
            let unauthorized: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: fixture.appendingPathComponent("fixture/preplay-captions"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let profile = "plex|\(fixture.absoluteString)|plex-activity-viewer"
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", profile, "-alwaysAuthenticateSavedProfiles", "NO",
                               "-mergeOpenServerLibraries", "NO", "-maximumBitrate", "0", "-resumePlayback", "YES"]
        app.launch()
        tap(destination("Settings", in: app), in: app)
        tap(app.descendants(matching: .any)["settings.detailStyle"].firstMatch, in: app)
        tap(app.buttons["settings.detailStyle.style.premiere"], in: app)
        tap(destination("Home", in: app), in: app)
        tap(app.buttons["catalog.item.41"].firstMatch, in: app)
        let version = app.descendants(matching: .any)["detail.premiere.version"].firstMatch
        let audio = app.descendants(matching: .any)["detail.premiere.audio"].firstMatch
        let subtitles = app.descendants(matching: .any)["detail.premiere.subtitles"].firstMatch
        choose("1080", from: version, in: app)
        try XCTUnwrap(audio.waitForExistence(timeout: 8) ? audio : nil, "Missing exact Plex pre-play Audio picker")
        choose("Alternate Japanese", from: audio, in: app)
        XCTAssertTrue(awaitSelection(on: audio, containing: "Alternate Japanese"))
        choose("720", from: version, in: app)
        XCTAssertTrue(audio.waitForNonExistence(timeout: 5), "Two indistinguishable English rows must remain Automatic")
        choose("1080", from: version, in: app)
        XCTAssertTrue(awaitSelection(on: audio, containing: "Automatic"))
        choose("Alternate Japanese", from: audio, in: app)
        choose("Alternate French", from: subtitles, in: app)
        let draft = try await receipt()
        XCTAssertTrue(draft.parts.isEmpty)
        XCTAssertTrue(draft.captions.isEmpty)
        XCTAssertTrue(draft.writes.isEmpty)
        let play = app.buttons["detail.play"]
        for _ in 0..<8 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        let playerAudio = app.buttons["playback.audioTracks"]
        XCTAssertTrue(playerAudio.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(awaitSelection(on: playerAudio, containing: "Japanese"))
        XCTAssertTrue(app.staticTexts["Plex fixture French cue"].waitForExistence(timeout: 12), app.debugDescription)
        let result = try await receipt()
        XCTAssertEqual(Set(result.parts), ["420"])
        XCTAssertEqual(result.captions, [94])
        XCTAssertEqual(Double(try XCTUnwrap(result.playing["41"])), 17_000, accuracy: 2_000)
        XCTAssertTrue(result.writes.isEmpty)
        XCTAssertTrue(result.unauthorized.isEmpty)
        let close = app.playerCloseControl
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.42)).tap() }
        tap(close, in: app)
    }

    @MainActor
    func testPlexPremiereAppliesOnlyTheSelectedEditionsLocalCaptionAndOff() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_PLEX_PREPLAY_CAPTIONS"] == "1",
              let input = ProcessInfo.processInfo.environment["MOONFIN_PLEX_HOME_ACTIVITY_URL"],
              let fixture = URL(string: input), fixture.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Plex pre-play caption fixture and seeded simulator profile.")
        }
        struct Receipt: Decodable {
            let parts: [String]
            let captions: [Int]
            let writes: [String]
            let playing: [String: Int]
            let unauthorized: [String]
        }
        func receipt() async throws -> Receipt {
            let (data, _) = try await URLSession.shared.data(from: fixture.appendingPathComponent("fixture/preplay-captions"))
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let profile = "plex|\(fixture.absoluteString)|plex-activity-viewer"
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", profile, "-alwaysAuthenticateSavedProfiles", "NO",
                               "-mergeOpenServerLibraries", "NO", "-maximumBitrate", "0", "-resumePlayback", "YES"]
        app.launch()
        tap(destination("Settings", in: app), in: app)
        tap(app.descendants(matching: .any)["settings.detailStyle"].firstMatch, in: app)
        tap(app.buttons["settings.detailStyle.style.premiere"], in: app)
        tap(destination("Home", in: app), in: app)
        tap(app.buttons["catalog.item.41"].firstMatch, in: app)
        let version = app.descendants(matching: .any)["detail.premiere.version"].firstMatch
        let subtitles = app.descendants(matching: .any)["detail.premiere.subtitles"].firstMatch
        let audio = app.descendants(matching: .any)["detail.premiere.audio"].firstMatch
        let play = app.buttons["detail.play"]
        let close = app.playerCloseControl
        choose("1080", from: version, in: app)
        tap(subtitles, in: app)
        XCTAssertFalse(app.buttons["Standard English"].exists)
        XCTAssertFalse(app.buttons["Saved embedded"].exists)
        tap(app.buttons["Alternate French"], in: app)
        XCTAssertFalse(audio.exists)
        for _ in 0..<8 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        XCTAssertTrue(app.staticTexts["Plex fixture French cue"].waitForExistence(timeout: 12), app.debugDescription)
        let first = try await receipt()
        XCTAssertEqual(Set(first.parts), ["420"])
        XCTAssertEqual(first.captions, [94])
        XCTAssertEqual(Double(try XCTUnwrap(first.playing["41"])), 17_000, accuracy: 2_000)
        XCTAssertTrue(first.writes.isEmpty)
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.42)).tap() }
        tap(close, in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        choose("720", from: version, in: app)
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))
        choose("1080", from: version, in: app)
        choose("Off", from: subtitles, in: app)
        for _ in 0..<8 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
        var second = try await receipt()
        for _ in 0..<20 where second.parts.count <= first.parts.count {
            try await Task.sleep(for: .milliseconds(250))
            second = try await receipt()
        }
        XCTAssertGreaterThan(second.parts.count, first.parts.count)
        XCTAssertEqual(Set(second.parts), ["420"])
        XCTAssertEqual(second.captions, [94])
        XCTAssertFalse(app.staticTexts["Plex fixture French cue"].exists)
        XCTAssertTrue(second.writes.isEmpty)
        XCTAssertTrue(second.unauthorized.isEmpty)
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.42)).tap() }
        tap(close, in: app)
    }

    @MainActor
    func testPremiereShowsAuthenticatedVersionDetailsAndPlaysTheSelectedSource() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_PREMIERE_MEDIA_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the local Premiere media fixture enabled.")
        }
        let app = try openFixtureTitle(style: "premiere")
        let critics = app.descendants(matching: .any)["detail.premiere.rating.critics"].firstMatch
        XCTAssertTrue(critics.waitForExistence(timeout: 10))
        XCTAssertEqual(critics.value as? String, "82%")

        let version = app.descendants(matching: .any)["detail.premiere.version"].firstMatch
        XCTAssertTrue(app.staticTexts["Standard English"].waitForExistence(timeout: 10))
        tap(version, in: app)
        tap(app.buttons["Alternate"], in: app)
        XCTAssertTrue(app.staticTexts["Alternate Japanese"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Standard English"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["detail.premiere.tracks"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["detail.premiere.file"].firstMatch.exists)

        let play = app.buttons["detail.play"]
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        XCTAssertTrue(app.buttons["playback.audioTracks"].waitForExistence(timeout: 12))
        tap(app.playerCloseControl, in: app)
        XCTAssertTrue(app.staticTexts["Alternate Japanese"].exists)
    }

    @MainActor
    func testPremiereChoosesSourceSpecificTracksAndPlaysOffOrAnExplicitSubtitle() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_PREMIERE_TRACK_CHOICES_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the local Premiere track-choices fixture enabled.")
        }
        let app = try openFixtureTitle(style: "premiere")
        let version = app.descendants(matching: .any)["detail.premiere.version"].firstMatch
        let audio = app.descendants(matching: .any)["detail.premiere.audio"].firstMatch
        let subtitles = app.descendants(matching: .any)["detail.premiere.subtitles"].firstMatch

        choose("Alternate", from: version, in: app)
        choose("Alternate Japanese", from: audio, in: app)
        choose("French Captions", from: subtitles, in: app)
        XCTAssertTrue(awaitSelection(on: audio, containing: "Alternate Japanese"))
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "French Captions"))

        choose("Standard", from: version, in: app)
        XCTAssertTrue(awaitSelection(on: audio, containing: "Automatic"))
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))
        choose("Alternate", from: version, in: app)
        XCTAssertTrue(awaitSelection(on: audio, containing: "Automatic"))
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))

        choose("Alternate Japanese", from: audio, in: app)
        choose("Off", from: subtitles, in: app)
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "Off"))
        playAndCloseFromPremiere(in: app)

        choose("Automatic", from: audio, in: app)
        choose("French Captions", from: subtitles, in: app)
        playAndCloseFromPremiere(in: app)
        XCTAssertTrue(awaitSelection(on: version, containing: "Alternate"))
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "French Captions"))
    }

    // Flutter's ordinary Details audio action uses the selected edition and only commits on selection.
    // Pinned Nouveau includes Search Subtitles for an authorized edition even before it has caption tracks.
    // Pinned Moonfin remembers a deliberate full or Off choice across episodes, with forced decoys kept distinct.
    @MainActor
    func testStockJellyfinNouveauEpisodeDetailsRestoresTheExactSeriesSubtitleChoice() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let raw = environment["MOONFIN_IPHONE_PRIMARY_SERIES_FIXTURE"], let data = raw.data(using: .utf8),
              let mode = environment["MOONFIN_IPHONE_PRIMARY_SERIES_MODE"] else {
            throw XCTSkip("Run with the two-viewer stock Jellyfin episode subtitle fixture.")
        }

        struct Fixture: Decodable {
            struct Episode: Decodable {
                let id: String
                let source: String
                let fullIndex: Int
                let fullName: String
                let forcedName: String
                let nativeName: String?
                let nativeIndex: Int?
                let nativeForcedName: String?
                let audioName: String?
                let audioIndex: Int?
            }

            struct Viewer: Decodable {
                let user: String
                let password: String
                let id: String
            }

            struct Series: Decodable {
                struct Other: Decodable {
                    let id: String
                    let title: String
                    let season: String
                    let episode: String
                    let library: String?
                }
                let library: String
                let series: String
                let season: String
                let first: Episode
                let second: Episode
                let guest: Viewer
                let other: Other
            }

            let url: URL
            let control: URL
            let key: String
            let user: String
            let password: String
            let userID: String
            let primarySeries: Series
        }

        struct Receipt: Decodable {
            let activeItem: String?
            let activeSource: String?
            let positionTicks: Int64?
            let preferencesUnchanged: Bool
            let playMethod: String?
        }

        let fixture = try JSONDecoder().decode(Fixture.self, from: data)
        XCTAssertEqual(fixture.url.host(), "127.0.0.1")
        XCTAssertEqual(fixture.control.host(), "127.0.0.1")
        let series = fixture.primarySeries
        let usesAudio = mode.hasPrefix("player-audio")
        let dismissesAudioMenu = mode == "player-audio-unchanged"
        if usesAudio {
            XCTAssertNotEqual(try XCTUnwrap(series.first.audioIndex), try XCTUnwrap(series.second.audioIndex))
            XCTAssertNotEqual(series.library, try XCTUnwrap(series.other.library))
        }
        let usesEmbedded = mode.hasPrefix("player-embedded")
        let dismissesMenu = mode == "player-unchanged" || mode == "player-embedded-unchanged"
        if usesEmbedded {
            XCTAssertNotEqual(try XCTUnwrap(series.first.nativeIndex), try XCTUnwrap(series.second.nativeIndex))
        }
        XCTAssertNotEqual(series.first.fullIndex, series.second.fullIndex)
        XCTAssertNotEqual(fixture.userID, series.guest.id)
        XCTAssertNotEqual(series.series, series.other.id)

        func receipt() async throws -> Receipt {
            var request = URLRequest(url: fixture.control.appending(path: "fixture/phone-series-state"))
            request.setValue(fixture.key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func waitForReceipt(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var state = try await receipt()
            while !condition(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt()
            }
            return state
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES", "-applyEDL", "YES",
                               "-maximumBitrate", "0", "-deviceID", "fixture-preplay-remote-subtitles-tv"]
        app.launch()
        defer { app.terminate() }

        func signIn(_ username: String, _ password: String) {
            for (field, value) in [(app.textFields["login.address"], fixture.url.absoluteString),
                                   (app.textFields["login.username"], username),
                                   (app.secureTextFields["login.password"], password)] {
                for _ in 0..<8 where !field.isHittable { app.swipeUp() }
                tap(field, in: app)
                field.typeText(value)
            }
            tap(app.buttons["login.signIn"], in: app)
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
            let postpone = app.sheets["Save Password?"].buttons["Not Now"]
            if postpone.waitForExistence(timeout: 3) {
                postpone.tap()
                if !postpone.waitForNonExistence(timeout: 2), postpone.isHittable { postpone.tap() }
                XCTAssertTrue(postpone.waitForNonExistence(timeout: 5))
            }
        }

        let subtitles = app.buttons["detail.subtitles"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        func openEpisode(seriesID: String, seasonID: String, episodeID: String, title: String) {
            tap(destination("Search", in: app), in: app)
            let search = app.searchFields.firstMatch
            tap(search, in: app)
            search.typeText(title)
            tap(app.buttons["catalog.item.\(seriesID)"].firstMatch, in: app)
            tap(app.buttons["catalog.item.\(seasonID)"].firstMatch, in: app)
            tap(app.buttons["catalog.item.\(episodeID)"].firstMatch, in: app)
            XCTAssertTrue(app.staticTexts["detail.style.nouveau"].waitForExistence(timeout: 8))
            XCTAssertTrue(subtitles.waitForExistence(timeout: 8))
        }

        func openSeriesEpisode(_ episode: Fixture.Episode) {
            openEpisode(seriesID: series.series, seasonID: series.season, episodeID: episode.id, title: "Moonfin Smart Fixture")
        }

        func showSubtitles() {
            tap(subtitles, in: app)
            XCTAssertTrue(app.navigationBars["Subtitle Track"].waitForExistence(timeout: 8))
        }

        signIn(fixture.user, fixture.password)
        openSeriesEpisode(series.first)
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))
        showSubtitles()
        let firstForced = usesEmbedded ? try XCTUnwrap(series.first.nativeForcedName) : series.first.forcedName
        XCTAssertTrue(app.buttons[firstForced].firstMatch.waitForExistence(timeout: 5))
        tap(app.navigationBars["Subtitle Track"].buttons["Cancel"], in: app)
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))

        func closePlayer() {
            let close = app.playerCloseControl
            for point in [CGVector(dx: 0.53, dy: 0.41), CGVector(dx: 0.27, dy: 0.60)]
            where !close.exists || !close.isHittable || !app.showsPlaybackControl(in: close.frame) {
                app.coordinate(withNormalizedOffset: point).tap()
                _ = close.waitForExistence(timeout: 2)
            }
            XCTAssertTrue(close.isHittable)
            let frame = close.frame
            app.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)
            ).tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        }

        if usesAudio {
            XCTAssertTrue(awaitSelection(on: audio, containing: "Automatic"))
            for _ in 0..<6 where !play.isHittable { app.swipeDown() }
            tap(play, in: app)
            let first = try await waitForReceipt { $0.activeItem == series.first.id && $0.positionTicks != nil }
            XCTAssertEqual(first.activeSource, series.first.source)
            XCTAssertEqual(first.playMethod, "DirectPlay")
            XCTAssertEqual(Double(try XCTUnwrap(first.positionTicks)) / 10_000_000, 6, accuracy: 1.0)
            let menu = app.buttons["playback.audioTracks"]
            let japanese = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Japanese")).firstMatch
            func revealAudioMenu() {
                for point in [CGVector(dx: 0.53, dy: 0.41), CGVector(dx: 0.27, dy: 0.60)] where !menu.isHittable {
                    app.coordinate(withNormalizedOffset: point).tap()
                    _ = menu.waitForExistence(timeout: 2)
                }
            }
            revealAudioMenu()
            XCTAssertTrue(awaitSelection(on: menu, containing: "English"))
            tap(menu, in: app)
            XCTAssertTrue(japanese.waitForExistence(timeout: 8))
            if dismissesAudioMenu {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.45)).tap()
                XCTAssertTrue(japanese.waitForNonExistence(timeout: 5))
                XCTAssertTrue(awaitSelection(on: menu, containing: "English"))
            } else {
                tap(japanese, in: app)
                XCTAssertTrue(awaitSelection(on: menu, containing: "Japanese"))
            }
            let selected = try await receipt()
            XCTAssertEqual(selected.activeItem, series.first.id)
            XCTAssertEqual(selected.activeSource, series.first.source)
            XCTAssertEqual(selected.playMethod, "DirectPlay")
            XCTAssertTrue(selected.preferencesUnchanged)
            closePlayer()
            XCTAssertTrue(audio.waitForExistence(timeout: 8))
            let stopped = try await waitForReceipt { $0.activeItem == nil }
            XCTAssertNil(stopped.activeItem)

            func openHome() {
                app.terminate()
                app.launch()
                XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
            }
            openHome()
            openSeriesEpisode(series.second)
            let expected = dismissesAudioMenu ? "Automatic" : try XCTUnwrap(series.second.audioName)
            XCTAssertTrue(awaitSelection(on: audio, containing: expected),
                          "Fresh Episode Details must restore only the deliberately selected same-series Audio choice.")
            if dismissesAudioMenu { return }

            func showAudioChoices() {
                tap(audio, in: app)
                XCTAssertTrue(app.navigationBars["Audio Track"].waitForExistence(timeout: 8))
            }
            showAudioChoices()
            XCTAssertTrue(app.buttons[expected].firstMatch.isSelected)
            let german = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "German")).firstMatch
            XCTAssertTrue(german.exists)
            XCTAssertFalse(german.isSelected)
            tap(app.navigationBars["Audio Track"].buttons["Cancel"], in: app)
            XCTAssertTrue(awaitSelection(on: audio, containing: expected))

            for _ in 0..<6 where !play.isHittable { app.swipeDown() }
            tap(play, in: app)
            let second = try await waitForReceipt { $0.activeItem == series.second.id && $0.positionTicks != nil }
            XCTAssertEqual(second.activeSource, series.second.source)
            XCTAssertEqual(second.playMethod, "DirectPlay")
            XCTAssertEqual(Double(try XCTUnwrap(second.positionTicks)) / 10_000_000, 9, accuracy: 1.0)
            revealAudioMenu()
            XCTAssertTrue(awaitSelection(on: menu, containing: "Japanese"))
            closePlayer()
            XCTAssertTrue(awaitSelection(on: audio, containing: expected))
            let ended = try await waitForReceipt { $0.activeItem == nil }
            XCTAssertTrue(ended.preferencesUnchanged)
            print("Exact stock iPhone successor Direct Play Japanese at \(second.positionTicks ?? 0) EDL source ticks, one Back.")
            showAudioChoices()
            tap(app.buttons["Automatic"].firstMatch, in: app)
            XCTAssertTrue(awaitSelection(on: audio, containing: "Automatic"))
            for _ in 0..<6 where !play.isHittable { app.swipeDown() }
            tap(play, in: app)
            let automatic = try await waitForReceipt { $0.activeItem == series.second.id && $0.positionTicks != nil }
            XCTAssertEqual(automatic.activeSource, series.second.source)
            XCTAssertEqual(automatic.playMethod, "DirectPlay")
            revealAudioMenu()
            XCTAssertTrue(awaitSelection(on: menu, containing: "English"))
            closePlayer()
            _ = try await waitForReceipt { $0.activeItem == nil }
            openHome()
            openSeriesEpisode(series.second)
            XCTAssertTrue(awaitSelection(on: audio, containing: expected),
                          "Episode-local Automatic must not erase the durable deliberate series choice.")

            openHome()
            let other = series.other
            openEpisode(seriesID: other.id, seasonID: other.season, episodeID: other.episode, title: other.title)
            XCTAssertTrue(awaitSelection(on: audio, containing: "Automatic"))

            openHome()
            tap(destination("Settings", in: app), in: app)
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
            let switchAccount = app.buttons["Switch or Add Account"].firstMatch
            let login = app.navigationBars["Connect to a Server"].firstMatch
            tap(switchAccount, in: app)
            if !login.waitForExistence(timeout: 3), switchAccount.isHittable { switchAccount.tap() }
            XCTAssertTrue(login.waitForExistence(timeout: 8))
            signIn(series.guest.user, series.guest.password)
            openSeriesEpisode(series.second)
            XCTAssertTrue(awaitSelection(on: audio, containing: "Automatic"))
            let final = try await receipt()
            XCTAssertTrue(final.preferencesUnchanged)
            print("Other series and ordinary viewer stayed Automatic after the durable Audio choice.")
            return
        }

        func captureRenderedCue(_ caption: String, rejecting decoy: String? = nil) async throws {
            let deadline = ContinuousClock.now + .seconds(12)
            while ContinuousClock.now < deadline {
                let screenshot = XCUIScreen.main.screenshot()
                let recognition = VNRecognizeTextRequest()
                try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
                let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                if text.localizedCaseInsensitiveContains(caption) {
                    if let decoy { XCTAssertFalse(text.localizedCaseInsensitiveContains(decoy)) }
                    let attachment = XCTAttachment(screenshot: screenshot)
                    attachment.name = "Stock Jellyfin iPhone \(caption)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                    return
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            XCTFail("Stock Jellyfin must visibly render \(caption).")
        }

        let playerChoice = mode.hasPrefix("player-")
        let selectsOff = mode == "off" || mode == "player-off"
        if playerChoice {
            for _ in 0..<6 where !play.isHittable { app.swipeDown() }
            tap(play, in: app)
            let started = try await waitForReceipt { $0.activeItem != nil && $0.positionTicks != nil }
            XCTAssertEqual(started.activeItem, series.first.id)
            XCTAssertEqual(started.activeSource, series.first.source)
            XCTAssertEqual(Double(try XCTUnwrap(started.positionTicks)) / 10_000_000, 6, accuracy: 1.0)
            let info = app.buttons["playback.information.open"]
            let menu = app.buttons["playback.externalSubtitles"]
            for point in [CGVector(dx: 0.53, dy: 0.41), CGVector(dx: 0.27, dy: 0.60)] where !menu.isHittable {
                app.coordinate(withNormalizedOffset: point).tap()
                _ = menu.waitForExistence(timeout: 2)
            }
            tap(info, in: app)
            let method = app.descendants(matching: .any)["playback.information.method"].firstMatch
            XCTAssertTrue(method.waitForExistence(timeout: 8))
            XCTAssertEqual(method.value as? String, "Direct Play")
            tap(app.buttons["Done"], in: app)

            for point in [CGVector(dx: 0.53, dy: 0.41), CGVector(dx: 0.27, dy: 0.60)] where !menu.isHittable {
                app.coordinate(withNormalizedOffset: point).tap()
                _ = menu.waitForExistence(timeout: 2)
            }
            let primaryBeforeOpening = menu.value as? String
            tap(menu, in: app)
            let caption = app.staticTexts["playback.subtitleText"]
            let full = usesEmbedded
                ? app.buttons.matching(NSPredicate(format: "label ==[c] %@", "French")).firstMatch
                : app.buttons[series.first.fullName].firstMatch
            if dismissesMenu {
                XCTAssertTrue(full.waitForExistence(timeout: 8))
                // Dismiss outside the system menu, clear of every subtitle choice.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.45)).tap()
                XCTAssertTrue(full.waitForNonExistence(timeout: 5))
                XCTAssertTrue(awaitSelection(on: menu, containing: try XCTUnwrap(primaryBeforeOpening)))
                XCTAssertFalse(caption.exists)
            } else if usesEmbedded {
                tap(full, in: app)
                XCTAssertTrue(awaitSelection(on: menu, containing: "French"))
                try await captureRenderedCue("Native French dialogue 1", rejecting: "Forced French decoy")
                XCTAssertFalse(caption.exists, "The AVKit embedded cue must be visible without a Moonfin sidecar overlay.")
            } else {
                tap(full, in: app)
                XCTAssertTrue(caption.waitForExistence(timeout: 8))
                XCTAssertEqual(caption.label, "Series full caption 1")
                if selectsOff {
                    tap(menu, in: app)
                    XCTAssertTrue(full.waitForExistence(timeout: 8))
                    let off = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Off")).firstMatch
                    if off.waitForExistence(timeout: 2) {
                        off.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    } else {
                        // The iOS system menu renders a visible Off row but can omit its accessibility node.
                        app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.22)).tap()
                    }
                    XCTAssertTrue(awaitSelection(on: menu, containing: "Off"))
                    XCTAssertTrue(caption.waitForNonExistence(timeout: 6))
                }
            }
            let unchanged = try await receipt()
            XCTAssertEqual(unchanged.activeItem, series.first.id)
            XCTAssertEqual(unchanged.activeSource, series.first.source)
            XCTAssertTrue(unchanged.preferencesUnchanged)
            closePlayer()
            XCTAssertTrue(subtitles.waitForExistence(timeout: 8))
            let ended = try await waitForReceipt { $0.activeItem == nil }
            XCTAssertNil(ended.activeItem)
            print("Exact Episode 1 Direct Play kept its source after the deliberate iPhone in-player menu action.")
        } else {
            let initialChoice = selectsOff ? "Off" : series.first.fullName
            showSubtitles()
            tap(app.buttons[initialChoice].firstMatch, in: app)
            XCTAssertTrue(awaitSelection(on: subtitles, containing: initialChoice))
            if selectsOff {
                showSubtitles()
                tap(app.buttons["Automatic"].firstMatch, in: app)
                XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))
            }
        }
        let before = try await receipt()
        XCTAssertNil(before.activeItem)
        XCTAssertTrue(before.preferencesUnchanged)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        openSeriesEpisode(series.second)
        let restored: String
        if selectsOff { restored = "Off" }
        else if dismissesMenu { restored = "Automatic" }
        else if usesEmbedded { restored = try XCTUnwrap(series.second.nativeName) }
        else { restored = series.second.fullName }
        XCTAssertTrue(awaitSelection(on: subtitles, containing: restored),
                      "Fresh iPhone Episode Details must restore only this viewer’s deliberate, exact series subtitle preference.")
        if dismissesMenu { return }
        showSubtitles()
        XCTAssertTrue(app.buttons[restored].firstMatch.isSelected)
        let secondForced = usesEmbedded ? try XCTUnwrap(series.second.nativeForcedName) : series.second.forcedName
        if !selectsOff { XCTAssertFalse(app.buttons[secondForced].firstMatch.isSelected) }
        tap(app.navigationBars["Subtitle Track"].buttons["Cancel"], in: app)

        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        let playing = try await waitForReceipt { $0.activeItem != nil && $0.positionTicks != nil }
        XCTAssertEqual(playing.activeItem, series.second.id)
        XCTAssertEqual(playing.activeSource, series.second.source)
        XCTAssertEqual(Double(try XCTUnwrap(playing.positionTicks)) / 10_000_000, 9, accuracy: 1.0)
        XCTAssertTrue(playing.preferencesUnchanged)
        if selectsOff {
            let cue = app.staticTexts["playback.subtitleText"]
            XCTAssertFalse(cue.waitForExistence(timeout: 2))
            XCTAssertTrue(app.playerCloseControl.exists || app.buttons["playback.information.open"].exists)
        } else if usesEmbedded {
            try await captureRenderedCue("Native French dialogue 2", rejecting: "Forced French decoy")
            XCTAssertFalse(app.staticTexts["playback.subtitleText"].exists)
            let info = app.buttons["playback.information.open"]
            if !info.isHittable {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41)).tap()
            }
            tap(info, in: app)
            let method = app.descendants(matching: .any)["playback.information.method"].firstMatch
            XCTAssertTrue(method.waitForExistence(timeout: 8))
            XCTAssertEqual(method.value as? String, "Direct Play")
            tap(app.buttons["Done"], in: app)
        } else {
            try await captureRenderedCue("Series full caption 2")
        }

        closePlayer()
        XCTAssertTrue(awaitSelection(on: subtitles, containing: restored))
        let stopped = try await waitForReceipt { $0.activeItem == nil }
        XCTAssertNil(stopped.activeItem)
        XCTAssertTrue(stopped.preferencesUnchanged)
        print("Exact second episode at \(playing.positionTicks ?? 0) source ticks with \(restored), one Back and unchanged provider preferences.")

        func restoreHome() {
            app.terminate()
            app.launch()
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        }

        if mode == "track" || mode == "player-track" || mode == "player-embedded" {
            restoreHome()
            let other = series.other
            openEpisode(seriesID: other.id, seasonID: other.season, episodeID: other.episode, title: other.title)
            XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"),
                          "A distinct series with matching caption metadata must not inherit the choice.")

            restoreHome()
            tap(destination("Settings", in: app), in: app)
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
            let switchAccount = app.buttons["Switch or Add Account"].firstMatch
            let login = app.navigationBars["Connect to a Server"].firstMatch
            tap(switchAccount, in: app)
            if !login.waitForExistence(timeout: 3), switchAccount.isHittable { switchAccount.tap() }
            XCTAssertTrue(login.waitForExistence(timeout: 8))
            signIn(series.guest.user, series.guest.password)
            openSeriesEpisode(series.second)
            XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"),
                          "Another ordinary viewer on the same stock server must not inherit the choice.")
            let unchanged = try await receipt()
            XCTAssertTrue(unchanged.preferencesUnchanged)
            print("Different series and different ordinary viewer remained Automatic on the same stock server.")
        }
    }

    @MainActor
    func testStockJellyfinNouveauSearchesAndInstallsTheExactEditionSubtitleBeforePlay() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_IPHONE_PREPLAY_REMOTE_SUBTITLE_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host() == "127.0.0.1",
              let control = environment[prefix + "CONTROL"].flatMap(URL.init(string:)), control.host() == "127.0.0.1",
              let itemID = environment[prefix + "ITEM"], let sourceID = environment[prefix + "SOURCE"],
              let username = environment[prefix + "USER"], let password = environment[prefix + "PASSWORD"],
              let controlKey = environment[prefix + "KEY"], let edition = environment[prefix + "EDITION"],
              let audioName = environment[prefix + "AUDIO"], let mode = environment[prefix + "MODE"] else {
            throw XCTSkip("Run against the disposable stock Jellyfin subtitle provider.")
        }

        struct Receipt: Decodable {
            let changedFiles: [String: [String]]
            let activeItem: String?
            let activeSource: String?
            let positionTicks: Int64?
            let preferencesUnchanged: Bool
            let itemPositionTicks: Int64
            let originalAudioIndex: Int
            let editionAudioIndex: Int?
            let deliveredAudioIndex: Int?
            let japaneseFileAudioIndex: Int
            let deliveredJapaneseFrequency: Int?
        }

        func controlData(_ route: String, method: String = "GET") async throws -> Data {
            var request = URLRequest(url: control.appending(path: "fixture/\(route)"))
            request.httpMethod = method
            request.setValue(controlKey, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }

        func receipt() async throws -> Receipt {
            try await JSONDecoder().decode(Receipt.self, from: controlData("state"))
        }

        func waitForReceipt(_ condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var state = try await receipt()
            while !condition(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                state = try await receipt()
            }
            return state
        }

        func assertNoWrite() async throws {
            let state = try await receipt()
            XCTAssertTrue(state.changedFiles.values.allSatisfy(\.isEmpty))
            XCTAssertTrue(state.preferencesUnchanged)
            XCTAssertNil(state.activeItem)
            XCTAssertEqual(state.editionAudioIndex, state.originalAudioIndex)
        }

        let viewerLanguage: String
        switch mode {
        case "primary-language": viewerLanguage = "prefer-german"
        case "metadata-language": viewerLanguage = "prefer-auto"
        case "audio-language", "english-language": viewerLanguage = "prefer-none"
        default: viewerLanguage = "prefer-french"
        }
        _ = try await controlData(viewerLanguage, method: "POST")
        if mode == "denied" { _ = try await controlData("revoke", method: "POST") }

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES", "-applyEDL", "YES",
                               "-maximumBitrate", "0", "-deviceID", "fixture-preplay-remote-subtitles-tv"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address.absoluteString),
                               (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        let passwordSave = app.sheets["Save Password?"]
        let postponePasswordSave = passwordSave.buttons["Not Now"]
        if postponePasswordSave.waitForExistence(timeout: 3) {
            postponePasswordSave.tap()
            if !passwordSave.waitForNonExistence(timeout: 2), postponePasswordSave.isHittable {
                postponePasswordSave.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(passwordSave.waitForNonExistence(timeout: 5))
        }
        if mode.hasPrefix("saved-") {
            try configureJellyfinPhoneSubtitleLanguages(in: app)
        }
        tap(destination("Search", in: app), in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("Moonfin EDL Fixture")
        tap(app.buttons["catalog.item.\(itemID)"].firstMatch, in: app)
        XCTAssertTrue(app.staticTexts["detail.style.nouveau"].waitForExistence(timeout: 8))

        let version = app.buttons["detail.version"].firstMatch
        let audio = app.buttons["detail.audio"].firstMatch
        let subtitles = app.buttons["detail.subtitles"].firstMatch
        choose(edition, from: version, in: app)
        XCTAssertTrue(awaitSelection(on: version, containing: edition))
        choose(audioName, from: audio, in: app)
        XCTAssertTrue(awaitSelection(on: audio, containing: audioName))
        XCTAssertTrue(subtitles.waitForExistence(timeout: 8), "An authorized empty edition must still offer Search Subtitles.")
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))
        tap(subtitles, in: app)

        let picker = app.navigationBars["Subtitle Track"]
        let download = app.buttons["detail.subtitles.download"].firstMatch
        let off = app.buttons["Off"].firstMatch
        XCTAssertTrue(off.waitForExistence(timeout: 8))
        if mode == "denied" {
            XCTAssertFalse(download.exists)
            tap(picker.buttons["Cancel"], in: app)
            try await assertNoWrite()
            XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))
            XCTAssertTrue(awaitSelection(on: version, containing: edition))
            XCTAssertTrue(awaitSelection(on: audio, containing: audioName))
            return
        }
        XCTAssertTrue(download.waitForExistence(timeout: 8),
                      "The authorized Nouveau edition needs pre-play Search Subtitles inside its Subtitle sheet.")
        tap(download, in: app)

        let results = app.navigationBars["Download Subtitles"]
        let french = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Moonfin integration French subtitle")).firstMatch
        XCTAssertTrue(results.waitForExistence(timeout: 8))
        let language = app.buttons["subtitle.search.language"].firstMatch
        let german = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Moonfin integration German subtitle")).firstMatch
        let english = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Moonfin integration subtitle")).firstMatch
        var appliedMode = mode
        if mode.hasPrefix("saved-") {
            XCTAssertTrue(language.waitForExistence(timeout: 8))
            XCTAssertEqual(language.value as? String, "Saved Languages")
            XCTAssertTrue(german.waitForExistence(timeout: 12))
            XCTAssertTrue(french.exists)
            XCTAssertTrue(english.exists)
            XCTAssertLessThan(german.frame.minY, french.frame.minY)
            XCTAssertLessThan(french.frame.minY, english.frame.minY)
            try await assertNoWrite()

            tap(language, in: app)
            let selected = app.buttons["subtitle.search.language.saved"].firstMatch
            XCTAssertTrue(selected.waitForExistence(timeout: 8))
            XCTAssertTrue(selected.isSelected)
            tap(app.buttons["subtitle.search.language.eng"].firstMatch, in: app)
            XCTAssertTrue(awaitSelection(on: language, containing: "English"))
            XCTAssertTrue(english.waitForExistence(timeout: 10))
            XCTAssertFalse(german.exists)
            XCTAssertFalse(french.exists)
            try await assertNoWrite()

            tap(results.buttons["Close"], in: app)
            XCTAssertTrue(results.waitForNonExistence(timeout: 10))
            tap(download, in: app)
            XCTAssertTrue(awaitSelection(on: language, containing: "Saved Languages"))
            XCTAssertTrue(german.waitForExistence(timeout: 12))
            XCTAssertTrue(french.exists)
            appliedMode = String(mode.dropFirst("saved-".count))
        } else if mode.hasSuffix("-language") {
            let expected: (name: String, result: XCUIElement)
            switch mode {
            case "primary-language": expected = ("German", german)
            case "metadata-language": expected = ("French", french)
            case "audio-language": expected = ("Japanese", app.staticTexts["No Subtitles Found"].firstMatch)
            default: expected = ("English", english)
            }
            XCTAssertTrue(language.waitForExistence(timeout: 8))
            XCTAssertEqual(language.value as? String, expected.name)
            XCTAssertTrue(expected.result.waitForExistence(timeout: 12))
            XCTAssertEqual([german, french, english].filter(\.exists).count, mode == "audio-language" ? 0 : 1)
            try await assertNoWrite()
            appliedMode = "cancel"
        }
        if appliedMode != "cancel" || mode == "cancel" || mode == "saved-cancel" {
            XCTAssertTrue(french.waitForExistence(timeout: 12))
        }
        try await assertNoWrite()
        if appliedMode == "cancel" {
            tap(results.buttons["Close"], in: app)
        } else {
            if appliedMode == "revoked" { _ = try await controlData("revoke", method: "POST") }
            tap(french, in: app)
            if appliedMode == "revoked" {
                let refusal = app.staticTexts["This account doesn’t have permission for that action."].firstMatch
                XCTAssertTrue(refusal.waitForExistence(timeout: 8))
                tap(results.buttons["Close"], in: app)
            }
        }
        XCTAssertTrue(results.waitForNonExistence(timeout: 16))
        if appliedMode == "cancel" || appliedMode == "revoked" {
            XCTAssertTrue(picker.waitForExistence(timeout: 8))
            tap(picker.buttons["Cancel"], in: app)
            XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))
            XCTAssertTrue(awaitSelection(on: version, containing: edition))
            XCTAssertTrue(awaitSelection(on: audio, containing: audioName))
            try await assertNoWrite()
            return
        }

        XCTAssertTrue(picker.waitForNonExistence(timeout: 10))
        XCTAssertTrue(awaitSelection(on: version, containing: edition))
        XCTAssertTrue(awaitSelection(on: audio, containing: audioName))
        let selectedCaption = try XCTUnwrap(subtitles.value as? String)
        XCTAssertTrue(selectedCaption.localizedCaseInsensitiveContains("French"))
        let saved = try await receipt()
        XCTAssertEqual(saved.changedFiles.filter { !$0.value.isEmpty }.keys.sorted(), [sourceID])
        XCTAssertEqual(saved.changedFiles[sourceID]?.count, 1)
        XCTAssertEqual(saved.changedFiles[sourceID]?.first?.hasSuffix(".fra.srt"), true)
        XCTAssertTrue(saved.preferencesUnchanged)
        XCTAssertNil(saved.activeItem)
        let audioIndex = try XCTUnwrap(saved.editionAudioIndex)
        if mode != "no-captions" { XCTAssertNotEqual(audioIndex, saved.originalAudioIndex) }

        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        let started = try await waitForReceipt { $0.activeSource != nil && $0.positionTicks != nil }
        XCTAssertEqual(started.activeItem, itemID)
        XCTAssertEqual(started.activeSource, sourceID)
        XCTAssertEqual(Double(try XCTUnwrap(started.positionTicks)) / 10_000_000, 7, accuracy: 0.9)
        let deadline = ContinuousClock.now + .seconds(16)
        var renderedCue: XCUIScreenshot?
        while renderedCue == nil, ContinuousClock.now < deadline {
            let screenshot = XCUIScreen.main.screenshot()
            let recognition = VNRecognizeTextRequest()
            try VNImageRequestHandler(data: screenshot.pngRepresentation).perform([recognition])
            let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            if text.localizedCaseInsensitiveContains("Sous-titre de Jellyfin") {
                renderedCue = screenshot
            } else {
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        let capture = XCTAttachment(screenshot: try XCTUnwrap(renderedCue, "The downloaded stock French cue must render on the same edition."))
        capture.name = "Stock Jellyfin iPhone pre-play subtitle cue"
        capture.lifetime = .keepAlways
        add(capture)
        let playing = try await waitForReceipt { $0.deliveredAudioIndex != nil }
        XCTAssertEqual(playing.activeItem, itemID)
        XCTAssertEqual(playing.activeSource, sourceID)
        XCTAssertEqual(playing.deliveredAudioIndex, playing.japaneseFileAudioIndex)
        XCTAssertEqual(try XCTUnwrap(playing.deliveredJapaneseFrequency), 880, accuracy: 1)
        XCTAssertTrue(playing.preferencesUnchanged)

        let close = app.playerCloseControl
        for point in [CGVector(dx: 0.53, dy: 0.41), CGVector(dx: 0.27, dy: 0.60)]
        where !close.exists || !close.isHittable || !app.showsPlaybackControl(in: close.frame) {
            app.coordinate(withNormalizedOffset: point).tap()
            _ = close.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(close.isHittable)
        let frame = close.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)
        ).tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        XCTAssertTrue(awaitSelection(on: version, containing: edition))
        XCTAssertTrue(awaitSelection(on: audio, containing: audioName))
        XCTAssertTrue(awaitSelection(on: subtitles, containing: selectedCaption))
        let ended = try await waitForReceipt { $0.activeItem == nil && $0.itemPositionTicks >= 70_000_000 }
        XCTAssertNil(ended.activeItem)
        XCTAssertGreaterThanOrEqual(ended.itemPositionTicks, 70_000_000)
        print("Exact stock French caption, same alternate EDL start at \(started.positionTicks ?? 0) ticks, Japanese stream mapped from \(saved.originalAudioIndex) to \(audioIndex) and FFmpeg delivered physical stream \(playing.japaneseFileAudioIndex) at 880 Hz. One Back matched.")
    }


    @MainActor
    private func configureJellyfinPhoneSubtitleLanguages(in app: XCUIApplication) throws {
        let settings = destination("Settings", in: app)
        func openLanguageSettings() {
            tap(settings, in: app)
            let finder = app.searchFields["Search settings"].firstMatch
            tap(finder, in: app)
            finder.typeText("Subtitle Download Languages")
            let result = app.buttons["settings.search.result.subtitle-download-languages"].firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 8),
                          "iPhone Playback settings needs a searchable Subtitle Download Languages destination.")
            tap(result, in: app)
        }
        func row(_ code: String) -> XCUIElement { app.buttons["settings.subtitleDownloadLanguages.choice.\(code)"].firstMatch }

        let title = app.navigationBars["Subtitle Download Languages"]
        let summary = app.staticTexts["settings.subtitleDownloadLanguages.summary"].firstMatch
        let save = app.buttons["settings.subtitleDownloadLanguages.save"].firstMatch
        let cancel = title.buttons["Cancel"].firstMatch
        let arabic = row("ara")
        openLanguageSettings()
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertEqual(summary.label, "Automatic")
        XCTAssertFalse(save.isEnabled)
        tap(arabic, in: app)
        XCTAssertTrue(arabic.isSelected)
        tap(cancel, in: app)
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))

        openLanguageSettings()
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertEqual(summary.label, "Automatic")
        XCTAssertFalse(arabic.isSelected)
        for code in ["deu", "fra", "eng", "fin", "ara"] {
            let choice = row(code)
            tap(choice, in: app)
            XCTAssertTrue(choice.isSelected)
        }
        let danish = row("dan")
        XCTAssertTrue(danish.exists)
        XCTAssertFalse(danish.isEnabled)
        let selectedNames = summary.label
        var position = selectedNames.startIndex
        for name in ["German", "French", "English", "Finnish", "Arabic"] {
            let match = try XCTUnwrap(selectedNames.range(of: name, range: position..<selectedNames.endIndex), selectedNames)
            position = match.upperBound
        }
        tap(save, in: app)
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))

        openLanguageSettings()
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertEqual(summary.label, selectedNames)
        XCTAssertFalse(save.isEnabled)
        tap(cancel, in: app)
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))
    }

    @MainActor
    func testJellyfinNouveauPreplaySubtitleUsesExactEditionPixelsAndSourceClock() async throws {
        try await verifyJellyfinPreplaySubtitle(premiere: false)
    }

    @MainActor
    func testJellyfinPremierePreplaySubtitleStillShowsTheExactCaption() async throws {
        try await verifyJellyfinPreplaySubtitle(premiere: true)
    }

    // The pinned Details dialog places embedded before external and maps Off to the provider's -1.
    @MainActor
    private func verifyJellyfinPreplaySubtitle(premiere: Bool) async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_IPHONE_JELLYFIN_PREPLAY_SUBTITLE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let mode = fixture["MOONFIN_IPHONE_JELLYFIN_PREPLAY_SUBTITLE_MODE"] else {
            throw XCTSkip("Run with the authenticated exact-edition subtitle fixture.")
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
            let (data, response) = try await URLSession.shared.data(from: url.appending(path: "fixture/title-versions"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func waitForReceipt(_ satisfies: ([Event]) -> Bool) async throws -> [Event] {
            let deadline = ContinuousClock.now + .seconds(12)
            var events = try await receipt()
            while !satisfies(events), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                events = try await receipt()
            }
            return events
        }

        let app = try openFixtureTitle(style: premiere ? "premiere" : nil, addressURL: url, title: "Edition Showcase",
                                       playbackArguments: ["-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"])
        let style = premiere ? "premiere" : "nouveau"
        XCTAssertTrue(app.staticTexts["detail.style.\(style)"].waitForExistence(timeout: 8))
        let version = app.descendants(matching: .any)[premiere ? "detail.premiere.version" : "detail.version"].firstMatch
        let subtitles = app.descendants(matching: .any)[premiere ? "detail.premiere.subtitles" : "detail.subtitles"].firstMatch
        let audio = app.descendants(matching: .any)[premiere ? "detail.premiere.audio" : "detail.audio"].firstMatch
        let french = app.buttons["Extended French Captions"].firstMatch
        let english = app.buttons["Extended English Captions"].firstMatch
        let german = app.buttons["Theatrical German Captions"].firstMatch
        let automatic = app.buttons["Automatic"].firstMatch
        let off = app.buttons["Off"].firstMatch
        let cancel = app.buttons["Cancel"].firstMatch
        let play = app.buttons["detail.play"].firstMatch

        choose("Extended Cut", from: version, in: app)
        XCTAssertTrue(awaitSelection(on: version, containing: "Extended Cut"))
        XCTAssertTrue(subtitles.waitForExistence(timeout: 8), "Nouveau Details needs pre-play Subtitles for the active edition.")
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))
        if premiere {
            choose("Extended French Captions", from: subtitles, in: app)
        } else {
            if mode == "explicit" {
                tap(audio, in: app)
                tap(app.buttons["Extended Japanese"].firstMatch, in: app)
                XCTAssertTrue(awaitSelection(on: audio, containing: "Extended Japanese"))
            }
            tap(subtitles, in: app)
            XCTAssertTrue(french.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(automatic.isSelected)
            XCTAssertTrue((english.value as? String)?.contains("Embedded") == true)
            XCTAssertTrue((french.value as? String)?.contains("External") == true)
            XCTAssertLessThan(english.frame.minY, french.frame.minY)
            XCTAssertFalse(german.exists)
            tap(cancel, in: app)
            XCTAssertTrue(french.waitForNonExistence(timeout: 5))
            XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))

            tap(subtitles, in: app)
            let choice = mode == "off" ? off : french
            tap(choice, in: app)
            XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
            tap(subtitles, in: app)
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            XCTAssertTrue(choice.isSelected)
            tap(mode == "automatic" ? automatic : cancel, in: app)
            XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
        }

        let switched = mode == "edition-switch"
        if switched {
            choose("Theatrical Cut", from: version, in: app)
            XCTAssertTrue(awaitSelection(on: version, containing: "Theatrical Cut"))
            XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))
            tap(subtitles, in: app)
            XCTAssertTrue(german.waitForExistence(timeout: 5))
            XCTAssertFalse(german.isSelected)
            XCTAssertFalse(french.exists)
            tap(cancel, in: app)
        }

        let selectedName = mode == "explicit" ? "Extended French Captions" : mode == "off" ? "Off" : "Automatic"
        XCTAssertTrue(awaitSelection(on: subtitles, containing: selectedName))
        let before = try await receipt()
        XCTAssertTrue(before.isEmpty)
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        let started = try await waitForReceipt { $0.contains { $0.event == "start" } && $0.contains { $0.event == "stream" } }
        let source = String(repeating: switched ? "a" : "b", count: 32)
        let index: Int? = mode == "explicit" ? 9 : mode == "off" ? -1 : nil
        let audioIndex: Int? = !premiere && mode == "explicit" ? 13 : nil
        let negotiations = started.filter { $0.event == "negotiate" }
        XCTAssertEqual(negotiations.count, 1)
        let negotiation = try XCTUnwrap(negotiations.first)
        let stream = try XCTUnwrap(started.first { $0.event == "stream" })
        let opening = try XCTUnwrap(started.first { $0.event == "start" })
        XCTAssertEqual(negotiation.source, source)
        XCTAssertEqual(negotiation.subtitle, index)
        XCTAssertEqual(negotiation.audio, audioIndex)
        XCTAssertEqual(stream.source, source)
        XCTAssertEqual(stream.subtitle, index)
        XCTAssertEqual(stream.audio, audioIndex)
        XCTAssertEqual(stream.session, negotiation.session)
        XCTAssertEqual(started.filter { $0.event == "edl" }.compactMap(\.source), [source])
        XCTAssertEqual(opening.source, source)
        XCTAssertEqual(opening.session, negotiation.session)
        XCTAssertEqual(Double(try XCTUnwrap(opening.ticks)) / 10_000_000, switched ? 6 : 9, accuracy: 0.3)
        let expectedPixels: [Int] = mode == "explicit" ? [0] : mode == "off" ? [] : switched ? [2] : [1]
        let matchingPixels = try await waitsForJellyfinPlaybackPixels(expectedPixels, in: app)
        XCTAssertTrue(matchingPixels, "The decoded picture must show only the exact expected caption color.")
        print("Exact Jellyfin pre-play subtitle index, decoded caption pixels, source-clock EDL, and paired audio matched.")

        let close = app.playerCloseControl
        for point in [CGVector(dx: 0.53, dy: 0.41), CGVector(dx: 0.27, dy: 0.60)]
        where !close.exists || !close.isHittable || !app.showsPlaybackControl(in: close.frame) {
            app.coordinate(withNormalizedOffset: point).tap()
            _ = close.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(close.isHittable, app.debugDescription)
        let frame = close.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)
        ).tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        XCTAssertTrue(awaitSelection(on: version, containing: switched ? "Theatrical Cut" : "Extended Cut"))
        XCTAssertTrue(awaitSelection(on: subtitles, containing: selectedName))
        if audioIndex != nil { XCTAssertTrue(awaitSelection(on: audio, containing: "Extended Japanese")) }
        let ended = try await waitForReceipt { $0.contains { $0.event == "stop" } }
        let stops = ended.filter { $0.event == "stop" }
        XCTAssertEqual(stops.count, 1)
        XCTAssertEqual(stops.first?.source, source)
        XCTAssertEqual(stops.first?.session, negotiation.session)
        print("One Back restored the same Jellyfin edition and both Details track choices.")
    }

    @MainActor
    private func waitsForJellyfinPlaybackPixels(_ expected: [Int], in app: XCUIApplication) async throws -> Bool {
        let width = 200, height = 400
        for attempt in 0..<20 {
            let screenshot = XCUIScreen.main.screenshot()
            let image = try XCTUnwrap(screenshot.image.cgImage)
            var buffer = [UInt8](repeating: 0, count: width * height * 4)
            let rendered = buffer.withUnsafeMutableBytes { storage -> Bool in
                let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                guard let context = CGContext(data: storage.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format)
                else { return false }
                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            XCTAssertTrue(rendered)
            var colors = [0, 0, 0]
            var picture = 0
            for y in 140..<260 {
                for x in 28..<172 {
                    let offset = (y * width + x) * 4
                    let r = Int(buffer[offset]), g = Int(buffer[offset + 1]), b = Int(buffer[offset + 2])
                    if r < 35, g < 155, b > 65, b > r + 50 { picture += 1 }
                    if min(r, g) > 170, b < 70 { colors[0] += 1 }
                    if min(r, b) > 170, g < 70 { colors[1] += 1 }
                    if min(g, b) > 170, r < 70 { colors[2] += 1 }
                }
            }
            let matches = colors.indices.allSatisfy { expected.contains($0) ? colors[$0] > 45 : colors[$0] < 8 }
            if picture > 1000 && matches {
                let attachment = XCTAttachment(screenshot: screenshot)
                attachment.name = "Exact Jellyfin pre-play subtitle picture"
                attachment.lifetime = .keepAlways
                add(attachment)
                return true
            }
            if attempt == 19 {
                print("Caption color receipt \(colors) over \(picture) decoded video pixels.")
                let attachment = XCTAttachment(screenshot: screenshot)
                attachment.name = "Caption pixel mismatch"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    @MainActor
    func testJellyfinNouveauPreplayAudioUsesTheExactEditionAndSourceClock() async throws {
        try await verifyJellyfinPreplayAudio(premiere: false)
    }

    @MainActor
    func testJellyfinPremiereAudioStillUsesTheExactAlternateRendition() async throws {
        try await verifyJellyfinPreplayAudio(premiere: true)
    }

    @MainActor
    private func verifyJellyfinPreplayAudio(premiere: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_IPHONE_JELLYFIN_PREPLAY_AUDIO_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let mode = environment["MOONFIN_IPHONE_JELLYFIN_PREPLAY_AUDIO_MODE"] else {
            throw XCTSkip("Run with the authenticated Jellyfin title editions and exact audio fixture.")
        }
        struct Event: Decodable {
            let event: String
            let source: String?
            let session: String?
            let audio: Int?
            let ticks: Int64?
            let frequency: Int?
        }
        struct Receipt: Decodable { let events: [Event] }
        func receipt() async throws -> [Event] {
            let (data, response) = try await URLSession.shared.data(from: url.appending(path: "fixture/title-versions"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func waitForReceipt(_ predicate: ([Event]) -> Bool) async throws -> [Event] {
            let deadline = ContinuousClock.now + .seconds(12)
            var events = try await receipt()
            while !predicate(events), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                events = try await receipt()
            }
            return events
        }

        let app = try openFixtureTitle(style: premiere ? "premiere" : nil, addressURL: url, title: "Edition Showcase",
                                       playbackArguments: ["-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"])
        let style = premiere ? "premiere" : "nouveau"
        XCTAssertTrue(app.staticTexts["detail.style.\(style)"].waitForExistence(timeout: 8))
        let version = app.descendants(matching: .any)[premiere ? "detail.premiere.version" : "detail.version"].firstMatch
        let audio = app.descendants(matching: .any)[premiere ? "detail.premiere.audio" : "detail.audio"].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        let japanese = app.buttons["Extended Japanese"].firstMatch
        let german = app.buttons["Theatrical German"].firstMatch
        choose("Extended Cut", from: version, in: app)
        XCTAssertTrue(awaitSelection(on: version, containing: "Extended Cut"))
        XCTAssertTrue(audio.waitForExistence(timeout: 8), "Nouveau Details needs Audio for the current edition.")
        XCTAssertTrue(awaitSelection(on: audio, containing: "Automatic"))
        if premiere {
            choose("Extended Japanese", from: audio, in: app)
        } else {
            tap(audio, in: app)
            XCTAssertTrue(japanese.waitForExistence(timeout: 8), app.debugDescription)
            let english = app.buttons["Extended English"].firstMatch
            XCTAssertTrue(english.exists)
            XCTAssertTrue((english.value as? String)?.contains("Default") == true)
            XCTAssertTrue(app.buttons["Automatic"].firstMatch.isSelected)
            XCTAssertFalse(german.exists)
            tap(app.buttons["Cancel"].firstMatch, in: app)
            XCTAssertTrue(japanese.waitForNonExistence(timeout: 5))
            XCTAssertTrue(awaitSelection(on: audio, containing: "Automatic"))
            tap(audio, in: app)
            tap(japanese, in: app)
            XCTAssertTrue(japanese.waitForNonExistence(timeout: 5))
            XCTAssertTrue(awaitSelection(on: audio, containing: "Extended Japanese"))
            tap(audio, in: app)
            XCTAssertTrue(japanese.waitForExistence(timeout: 5))
            XCTAssertTrue(japanese.isSelected)
            if mode == "automatic" {
                tap(app.buttons["Automatic"].firstMatch, in: app)
            } else {
                tap(app.buttons["Cancel"].firstMatch, in: app)
            }
            XCTAssertTrue(japanese.waitForNonExistence(timeout: 5))
        }

        let switchesEdition = mode == "edition-switch"
        if switchesEdition {
            choose("Theatrical Cut", from: version, in: app)
            XCTAssertTrue(awaitSelection(on: version, containing: "Theatrical Cut"))
            XCTAssertTrue(awaitSelection(on: audio, containing: "Automatic"))
            tap(audio, in: app)
            XCTAssertTrue(german.waitForExistence(timeout: 5))
            XCTAssertFalse(german.isSelected)
            XCTAssertFalse(japanese.exists)
            tap(app.buttons["Cancel"].firstMatch, in: app)
        }
        let explicit = mode == "explicit"
        let selectedAudio = explicit ? "Extended Japanese" : "Automatic"
        XCTAssertTrue(awaitSelection(on: audio, containing: selectedAudio))
        let beforePlay = try await receipt()
        XCTAssertTrue(beforePlay.isEmpty, "Selecting or cancelling must not start playback.")
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        let started = try await waitForReceipt { $0.contains { $0.event == "start" } && $0.contains { $0.event == "stream" } }
        let source = String(repeating: switchesEdition ? "a" : "b", count: 32)
        let index: Int? = explicit ? 13 : nil
        let negotiations = started.filter { $0.event == "negotiate" }
        XCTAssertEqual(negotiations.count, 1)
        let negotiation = try XCTUnwrap(negotiations.first)
        XCTAssertEqual(negotiation.source, source)
        XCTAssertEqual(negotiation.audio, index)
        let stream = try XCTUnwrap(started.first { $0.event == "stream" })
        XCTAssertEqual(stream.source, source)
        XCTAssertEqual(stream.session, negotiation.session)
        XCTAssertEqual(stream.audio, index)
        XCTAssertEqual(Double(try XCTUnwrap(stream.frequency)), switchesEdition ? 440 : (explicit ? 880 : 660), accuracy: 1)
        XCTAssertEqual(started.filter { $0.event == "edl" }.compactMap(\.source), [source])
        let opening = try XCTUnwrap(started.first { $0.event == "start" })
        XCTAssertEqual(opening.source, source)
        XCTAssertEqual(opening.session, negotiation.session)
        XCTAssertEqual(Double(try XCTUnwrap(opening.ticks)) / 10_000_000, switchesEdition ? 6 : 9, accuracy: 0.3)
        let decodedPicture = try await waitsForJellyfinPlaybackPixels([], in: app)
        XCTAssertTrue(decodedPicture, "Playback must draw a video frame before testing the player controls.")

        let close = app.playerCloseControl
        for point in [CGVector(dx: 0.53, dy: 0.41), CGVector(dx: 0.27, dy: 0.60)]
        where !close.exists || !close.isHittable || !app.showsPlaybackControl(in: close.frame) {
            app.coordinate(withNormalizedOffset: point).tap()
            _ = close.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(close.isHittable, app.debugDescription)
        let closeFrame = close.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: closeFrame.midX - app.frame.minX, dy: closeFrame.midY - app.frame.minY)
        ).tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        XCTAssertTrue(awaitSelection(on: version, containing: switchesEdition ? "Theatrical Cut" : "Extended Cut"))
        XCTAssertTrue(awaitSelection(on: audio, containing: selectedAudio))
        let ended = try await waitForReceipt { $0.contains { $0.event == "stop" } }
        let stops = ended.filter { $0.event == "stop" }
        XCTAssertEqual(stops.count, 1)
        XCTAssertEqual(stops.first?.source, source)
        XCTAssertEqual(stops.first?.session, negotiation.session)
        print("Exact Jellyfin iPhone edition, decoded audio frequency, source-time EDL, and one Back passed.")
    }

    @MainActor
    func testChapterStartsSelectedVersionAtTheOriginalEDLBoundary() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_TITLE_CHAPTERS_FIXTURE"] == "1",
              let address = ProcessInfo.processInfo.environment["MOONFIN_NATIVE_TRACK_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local title chapters fixture enabled.")
        }
        let app = try openFixtureTitle(style: "modern", resumeRewind: "5 seconds")
        let chapters = app.buttons["detail.tabs.chapters"]
        tap(chapters, in: app)
        XCTAssertTrue(app.buttons["Standard Opening"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["detail.play"].label, "Resume")
        XCTAssertFalse(app.buttons["Inside the Edit"].exists)

        let version = app.descendants(matching: .any)["detail.version"].firstMatch
        choose("Alternate", from: version, in: app)
        XCTAssertFalse(app.buttons["Standard Opening"].exists)
        tap(app.buttons["Inside the Edit"], in: app)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 12))

        let result = try await chapterReport(from: url)
        let playing = try XCTUnwrap(result.startReports.first)
        XCTAssertEqual(playing.source, "33333333333333333333333333333333")
        XCTAssertEqual(result.edlSources, ["33333333333333333333333333333333"])
        let position = try XCTUnwrap(playing.position)
        XCTAssertTrue((239_000_000..<260_000_000).contains(position),
                      "Expected playback to start at the edited boundary at 24 seconds, received \(position) ticks.")
        tap(app.playerCloseControl, in: app)
    }

    private struct ChapterReport: Decodable {
        struct Start: Decodable {
            let source: String?
            let position: Int64?
        }

        let startReports: [Start]
        let edlSources: [String]
    }

    private func chapterReport(from url: URL) async throws -> ChapterReport {
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/title-chapters"))
            let report = try JSONDecoder().decode(ChapterReport.self, from: data)
            if !report.startReports.isEmpty { return report }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return try XCTUnwrap(nil as ChapterReport?, "The local fixture never received playback start.")
    }

    @MainActor
    private func choose(_ title: String, from picker: XCUIElement, in app: XCUIApplication) {
        tap(picker, in: app)
        let option = app.buttons[title].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 8))
        option.tap()
    }

    @MainActor
    private func playAndCloseFromPremiere(in app: XCUIApplication) {
        let play = app.buttons["detail.play"]
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        XCTAssertTrue(app.buttons["playback.timeline.open"].waitForExistence(timeout: 12))
        tap(app.playerCloseControl, in: app)
    }

    @MainActor
    private func openFixtureTitle(style: String? = nil, resumeRewind: String? = nil, castFixture: URL? = nil,
                                  addressURL: URL? = nil, title: String = "Native Track Fixture",
                                  playbackArguments: [String] = []) throws -> XCUIApplication {
        guard let url = addressURL ?? ProcessInfo.processInfo.environment["MOONFIN_NATIVE_TRACK_FIXTURE_URL"].flatMap(URL.init(string:)),
              url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local multitrack fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"] + playbackArguments
        if let castFixture {
            app.launchEnvironment["MOONFIN_CHROMECAST_FIXTURE_URL"] = castFixture.absoluteString
            app.launchArguments += ["-alwaysAuthenticateSavedProfiles", "NO", "-applyEDL", "NO"]
        }
        if resumeRewind != nil {
            app.launchArguments += ["-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        }
        app.launch()
        for (field, value) in [(app.textFields["login.address"], url.absoluteString), (app.textFields["login.username"], "viewer")] {
            if castFixture != nil {
                revealCastLoginControl(field, in: app)
            } else {
                for _ in 0..<18 where !field.exists || !field.isHittable { app.swipeUp() }
            }
            tap(field, in: app)
            field.typeText(value)
        }
        if castFixture != nil { revealCastLoginControl(app.buttons["login.signIn"], in: app) }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        if let style {
            tap(destination("Settings", in: app), in: app)
            tap(app.descendants(matching: .any)["settings.detailStyle"].firstMatch, in: app)
            tap(app.buttons["settings.detailStyle.style.\(style)"], in: app)
            if let resumeRewind {
                tap(app.navigationBars["Detail Style"].buttons.firstMatch, in: app)
                let rewind = app.descendants(matching: .any)["settings.playback.resumeRewind"].firstMatch
                choose(resumeRewind, from: rewind, in: app)
                XCTAssertTrue(awaitSelection(on: rewind, containing: resumeRewind))
            }
        }
        tap(destination("Search", in: app), in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText(title)
        tap(app.buttons["catalog.item.11111111111111111111111111111111"], in: app)
        return app
    }

    @MainActor
    private func revealCastLoginControl(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<36 where !element.exists { app.swipeUp(velocity: .fast) }
        let form = app.collectionViews.firstMatch
        let upper = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.26))
        let lower = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.51))
        let navigation = app.navigationBars.firstMatch
        let top = navigation.exists ? navigation.frame.maxY : app.frame.minY
        let keyboard = app.keyboards.firstMatch
        for _ in 0..<8 {
            let y = element.frame.midY
            let bottom = keyboard.exists && keyboard.frame.minY > top ? keyboard.frame.minY : app.frame.maxY
            if element.isHittable, y > top + 24, y < bottom - 24 { return }
            if y <= top + 24 { upper.press(forDuration: 0.05, thenDragTo: lower) }
            else { lower.press(forDuration: 0.05, thenDragTo: upper) }
        }
    }

    @MainActor
    private func destination(_ title: String, in app: XCUIApplication) -> XCUIElement {
        let tab = app.tabBars.buttons[title].firstMatch
        if tab.exists { return tab }
        let button = app.buttons[title].firstMatch
        if !button.exists {
            let sidebar = app.buttons["Show Sidebar"].firstMatch
            if sidebar.isHittable { sidebar.tap() }
        }
        return button
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func awaitSelection(on element: XCUIElement, containing value: String) -> Bool {
        let currentSelection = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", value, value),
            object: element
        )
        return XCTWaiter.wait(for: [currentSelection], timeout: 6) == .completed
    }
    // The pinned Flutter seekbar stages and crops the selected source tile, then commits on release.
    @MainActor
    func testStockJellyfinIPhoneTimelinePreviewsTheSelectedEditionBeforeSeeking() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard fixture["MOONFIN_IPHONE_INLINE_PREVIEW"] == "1",
              let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"],
              let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let item = fixture["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = fixture["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let edition = fixture["MOONFIN_TV_PLAYBACK_INFO_CUT"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone inline preview fixture.")
        }
        let scrub = fixture["MOONFIN_IPHONE_SCRUB_PAUSE"].flatMap { $0.isEmpty ? nil : $0 }
        let filmstrip = fixture["MOONFIN_IPHONE_INLINE_FILMSTRIP"] == "1"
        let fullScreen = fixture["MOONFIN_IPHONE_INLINE_FULLSCREEN"] == "1"
        let expectedLayout = fullScreen ? "Full Screen" : "Filmstrip"
        let beginsPaused = scrub == nil || scrub == "paused"
        let expectsPreview = scrub != "disabled" && scrub != "unavailable"
        continueAfterFailure = false
        struct Event: Decodable {
            let event: String
            let item: String
            let source: String?
            let session: String?
            let ticks: Int64?
            let paused: Bool?
            let method: String?
            let status: Int
            let sheet: String?
            let authorized: Bool
        }
        struct Receipt: Decodable { let events: [Event] }
        func fixtureResponse(_ route: String, method: String = "GET") async throws -> (Data, Int?) {
            var request = URLRequest(url: address.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode)
        }
        func events() async throws -> [Event] {
            let (data, status) = try await fixtureResponse("state")
            XCTAssertEqual(status, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func seconds(_ value: String?) -> Int? {
            let parts = value?.split(separator: ":").compactMap { Int($0) } ?? []
            return parts.count >= 2 ? parts.reduce(0) { $0 * 60 + $1 } : nil
        }

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES",
                               "-applyEDL", "YES", "-maximumBitrate", "0"]
        if filmstrip { app.launchArguments += ["-playback.skipForwardSeconds", "15"] }
        app.launch()
        defer { app.terminate() }
        for (field, value) in [(app.textFields["login.address"], address.absoluteString),
                               (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"]
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.isHittable {
                postponePassword.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5))
        }

        let settings = app.tabBars.buttons["Settings"].firstMatch
        let home = app.tabBars.buttons["Home"].firstMatch
        for _ in 0..<3 where !settings.isHittable {
            if (home.value as? String)?.contains("Collapsed") == true { home.tap() }
            else { app.swipeDown() }
        }
        XCTAssertTrue(settings.isHittable, app.debugDescription)
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8), app.debugDescription)
        let settingsSearch = app.searchFields.firstMatch
        XCTAssertTrue(settingsSearch.waitForExistence(timeout: 6), app.debugDescription)
        settingsSearch.tap()
        settingsSearch.typeText("video timeline")
        tap(app.buttons["settings.search.result.video-timeline"], in: app)
        let enabled = app.switches["settings.videoTimeline.enabled"]
        XCTAssertTrue(enabled.waitForExistence(timeout: 6), app.debugDescription)
        let control = enabled.switches.firstMatch
        if enabled.value as? String != "1" { tap(control.exists ? control : enabled, in: app) }

        let layoutPicker = app.buttons["settings.videoTimeline.storyboard.layout"]
        var foundRequestedLayout = false
        if (filmstrip || fullScreen), layoutPicker.exists {
            XCTAssertEqual(layoutPicker.value as? String, "Single Thumbnail")
            tap(layoutPicker, in: app)
            let single = app.buttons["Single Thumbnail"].firstMatch
            XCTAssertTrue(single.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(app.buttons["Filmstrip"].firstMatch.exists)
            let choice = app.buttons[expectedLayout].firstMatch
            foundRequestedLayout = choice.exists
            if foundRequestedLayout {
                choice.tap()
                XCTAssertEqual(layoutPicker.value as? String, expectedLayout)
            } else {
                single.tap()
            }
        }
        let pauseSetting = app.switches["settings.videoTimeline.pauseWhileScrubbing"]
        let foundPauseSetting = pauseSetting.exists
        if scrub == "off" {
            XCTAssertTrue(pauseSetting.isHittable, app.debugDescription)
            XCTAssertEqual(pauseSetting.value as? String, "1")
            let toggle = pauseSetting.switches.firstMatch
            tap(toggle.exists ? toggle : pauseSetting, in: app)
            XCTAssertEqual(pauseSetting.value as? String, "0")
        } else if scrub == "disabled" {
            let trickPlay = app.switches["settings.videoTimeline.storyboard.enabled"]
            XCTAssertTrue(trickPlay.isHittable, app.debugDescription)
            XCTAssertEqual(trickPlay.value as? String, "1")
            let toggle = trickPlay.switches.firstMatch
            tap(toggle.exists ? toggle : trickPlay, in: app)
            XCTAssertEqual(trickPlay.value as? String, "0")
            XCTAssertTrue(pauseSetting.waitForNonExistence(timeout: 4))
        } else if scrub != nil, foundPauseSetting {
            XCTAssertEqual(pauseSetting.value as? String, "1")
        }

        tap(destination("Search", in: app), in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("Playback Diagnostics Fixture")
        tap(app.buttons["catalog.item.\(item)"].firstMatch, in: app)
        let version = app.buttons["detail.version"].firstMatch
        choose(edition, from: version, in: app)
        XCTAssertTrue(awaitSelection(on: version, containing: edition))
        let play = app.buttons["detail.play"].firstMatch
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)

        let slider = app.sliders["playback.videoTimeline.slider"]
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.6))
        if !slider.exists { picture.tap() }
        XCTAssertTrue(slider.waitForExistence(timeout: 10), app.debugDescription)
        let native = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause"))
        let nativePause = native.matching(NSPredicate(format: "label == %@", "Pause")).firstMatch
        let nativePlay = native.matching(NSPredicate(format: "label == %@", "Play")).firstMatch
        if beginsPaused {
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
        } else if !nativePause.isHittable {
            picture.tap()
            XCTAssertTrue(nativePause.waitForExistence(timeout: 4), app.debugDescription)
        }
        let initial = try XCTUnwrap(seconds(slider.value as? String))
        let duration = try XCTUnwrap(seconds(app.staticTexts["playback.videoTimeline.belowRight"].label))
        XCTAssertGreaterThanOrEqual(initial, filmstrip ? 50 : 34)
        XCTAssertEqual(duration, 64)
        let before = try await events()
        let start = try XCTUnwrap(before.first { $0.event == "start" && $0.item == item })
        XCTAssertEqual(start.source, source)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertTrue(start.authorized)
        XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, filmstrip ? 50 : 35, accuracy: 0.7)
        XCTAssertTrue(before.contains { $0.event == "edl" && $0.source == source && $0.status == 200 && $0.authorized })
        XCTAssertFalse(before.contains { $0.event == "preview" })

        let track = slider.frame
        let closeFrame = fullScreen ? app.buttons["playback-close"].frame : .zero
        let nativeTransportFrame = fullScreen && scrub == "on" ? nativePause.frame : .zero
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let thumb = origin.withOffset(CGVector(dx: track.minX + Double(initial) / Double(duration) * track.width, dy: track.midY))
        let fraction = scrub == nil ? 0.43 : 0.395
        let target = origin.withOffset(CGVector(dx: track.minX + fraction * track.width, dy: track.midY))
        if scrub != nil {
            let (_, status) = try await fixtureResponse("inline-scrub/arm", method: "POST")
            XCTAssertEqual(status, 202)
        }
        thumb.press(forDuration: 0.1, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: fullScreen ? 12 : 6)

        func imageAt(_ route: String, description: String) async throws -> CGImage {
            let (png, status) = try await fixtureResponse(route)
            XCTAssertEqual(status, 200, "Capture the source while the native slider is held.")
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = description
            attachment.lifetime = .keepAlways
            add(attachment)
            return try XCTUnwrap(UIImage(data: png)?.cgImage)
        }
        let viewport = app.frame
        func countColor(in image: CGImage, region: CGRect, matches: (UInt8, UInt8, UInt8) -> Bool) throws -> Int {
            let scale = Double(image.width) / viewport.width
            let crop = try XCTUnwrap(image.cropping(to: CGRect(
                x: region.minX * scale, y: region.minY * scale, width: region.width * scale, height: region.height * scale
            ).integral))
            let width = 120
            let height = 60
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            try pixels.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return stride(from: 0, to: pixels.count, by: 4).filter { index in
                matches(pixels[index], pixels[index + 1], pixels[index + 2])
            }.count
        }
        let fittedHeight = viewport.width * 272 / 640
        let fittedTop = viewport.midY - fittedHeight / 2
        let fittedBottom = viewport.midY + fittedHeight / 2
        let coverProbe = CGRect(x: viewport.width * 0.03, y: fittedTop + 10, width: viewport.width * 0.94, height: 7)
        func verifyFullCover(_ image: CGImage, checkTransport: Bool) throws {
            let bottomProbe = coverProbe.offsetBy(dx: 0, dy: fittedBottom - 17 - coverProbe.minY)
            for band in [coverProbe, bottomProbe] {
                let green = try countColor(in: image, region: band) { red, green, blue in
                    green > 150 && red < 65 && blue < 65
                }
                XCTAssertGreaterThan(green, 6_000, "The selected wide tile must fill the picture width to both fitted edges.")
            }
            for y in [fittedTop - 14, fittedBottom + 7] {
                let matte = CGRect(x: viewport.width * 0.04, y: y, width: 28, height: 6)
                let black = try countColor(in: image, region: matte) { red, green, blue in
                    max(red, max(green, blue)) < 35
                }
                XCTAssertGreaterThan(black, 6_000, "The centered wide cover must leave a black matte outside the fitted picture.")
            }
            let controls = checkTransport ? [closeFrame, nativeTransportFrame] : [closeFrame]
            for frame in controls {
                XCTAssertFalse(frame.isEmpty)
                let glyph = frame.insetBy(dx: frame.width * 0.12, dy: frame.height * 0.12)
                let visible = try countColor(in: image, region: glyph) { red, green, blue in
                    min(red, min(green, blue)) > 215
                }
                XCTAssertGreaterThan(visible, 120, "Playback controls must remain visible above the Full Screen preview.")
            }
        }
        func verifyPreview(_ image: CGImage) throws {
            let area = CGRect(x: 0, y: track.maxY, width: viewport.width, height: 115)
            let green = try countColor(in: image, region: area) { red, green, blue in
                green > 150 && red < 65 && blue < 65
            }
            if expectsPreview {
                XCTAssertGreaterThan(green, 90, "The visible tile must come from the edited range of the selected edition.")
                XCTAssertLessThan(green, 2_500, "The original picture should remain behind the compact preview until release.")
                if filmstrip {
                    let earlier = CGRect(x: 0, y: area.minY, width: area.width * 0.28, height: area.height)
                    let later = CGRect(x: area.width * 0.60, y: area.minY, width: area.width * 0.40, height: area.height)
                    let red = try countColor(in: image, region: earlier) { red, green, blue in
                        red > 150 && green < 65 && blue < 65
                    }
                    let cyan = try countColor(in: image, region: later) { red, green, blue in
                        red < 65 && green > 150 && blue > 150
                    }
                    print("Jellyfin iPhone Filmstrip tile color counts: \(red), \(green), \(cyan)")
                    XCTAssertGreaterThan(red, 500, "Filmstrip should show the red tile one configured skip earlier.")
                    XCTAssertGreaterThan(cyan, 500, "Filmstrip should show the cyan tile one configured skip later from the next sheet.")
                }
            } else {
                XCTAssertLessThan(green, 90, "An unavailable or disabled tile should leave only the original picture.")
            }
        }
        if fullScreen {
            let image = try await imageAt("inline-scrub/1", description: "Jellyfin Full Screen selected edition while dragging")
            try verifyFullCover(image, checkTransport: scrub == "on")
            XCTAssertTrue(foundRequestedLayout, "The Jellyfin iPhone Timeline needs a Full Screen layout option.")
            XCTAssertTrue(foundPauseSetting, "Full Screen must keep the Pause While Scrubbing setting.")
        } else if let scrub {
            let pictureTop = (viewport.height - viewport.width * 9 / 16) / 2
            let markerOffset = filmstrip ? 0.47 : 0.16
            let marker = CGRect(x: viewport.width * 0.15, y: pictureTop + viewport.width * markerOffset,
                                width: viewport.width * 0.05, height: viewport.width * 0.027)
            var whiteCounts: [Int] = []
            var previewImage: CGImage?
            for index in 0..<4 {
                let image = try await imageAt("inline-scrub/\(index)", description: "Jellyfin \(scrub) source frame \(index)")
                if index == 1 { previewImage = image }
                whiteCounts.append(try countColor(in: image, region: marker) { red, green, blue in
                    red > 180 && green > 180 && blue > 180
                })
            }
            let variation = (whiteCounts.max() ?? 0) - (whiteCounts.min() ?? 0)
            print("Jellyfin iPhone \(scrub) held-frame marker counts: \(whiteCounts)")
            if scrub == "on" || scrub == "paused" {
                XCTAssertLessThan(variation, 100, "An enabled and available preview must hold the actual source frames.")
            } else {
                XCTAssertGreaterThan(variation, 2_000, "The actual source frames must advance without an active preview hold.")
            }
            try verifyPreview(XCTUnwrap(previewImage))
            XCTAssertTrue(foundPauseSetting, "The iPhone Video Timeline must expose Pause While Scrubbing before it is configured.")
            if filmstrip {
                XCTAssertTrue(foundRequestedLayout, "The Jellyfin iPhone Timeline needs its own Filmstrip layout option.")
            }
        } else {
            try await verifyPreview(imageAt("inline-preview-capture", description: "Jellyfin exact edition while dragging on iPhone"))
        }

        let expectedLanding = beginsPaused ? 30...32 : 30...35
        let landed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard slider.exists, let time = seconds(slider.value as? String) else { return false }
            return expectedLanding.contains(time)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [landed], timeout: 6), .completed, "Release inside the EDL cut must land at its end on the original source clock.")
        XCTAssertFalse(app.images["playback.videoTimeline.storyboard"].exists)
        if fullScreen {
            XCTAssertFalse(app.images["playback.videoTimeline.storyboard.full"].exists)
            let restoredPicture = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let image = app.screenshot().image.cgImage else { return false }
                let blue = try? countColor(in: image, region: coverProbe) { red, green, blue in
                    blue > 150 && red < 65 && green < 65
                }
                return (blue ?? 0) > 6_000
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [restoredPicture], timeout: 5), .completed,
                           "Release must clear the cover and restore the actual picture at the cut boundary.")
        }
        if beginsPaused {
            XCTAssertTrue(nativePlay.exists, "Scrubbing an already-paused source should leave it paused.")
        }
        let close = app.revealPlayerCloseControl()
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(play.waitForExistence(timeout: 6), "One Close should return to the selected title details.")
        XCTAssertTrue(awaitSelection(on: version, containing: edition))

        let deadline = ContinuousClock.now + .seconds(8)
        var final = try await events()
        while !final.contains(where: { $0.event == "stop" && $0.session == start.session }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(120))
            final = try await events()
        }
        let stops = final.filter { $0.event == "stop" && $0.item == item }
        XCTAssertEqual(stops.count, 1)
        XCTAssertEqual(stops.first?.source, source)
        XCTAssertEqual(stops.first?.session, start.session)
        let stopTicks = try XCTUnwrap(stops.first?.ticks)
        if beginsPaused {
            XCTAssertEqual(Double(stopTicks) / 10_000_000, 31, accuracy: 1, "EDL must report the cut boundary in source time.")
        } else {
            let transport = final.dropFirst(before.count).filter { $0.event == "progress" && $0.session == start.session }
            let boundary = try XCTUnwrap(transport.firstIndex {
                abs(Double($0.ticks ?? 0) / 10_000_000 - 31) < 0.7
            }, "The committed seek must report original source second 31 after EDL.")
            XCTAssertTrue(transport[boundary...].contains { $0.paused == false })
            XCTAssertGreaterThanOrEqual(stopTicks, 310_000_000)
            if scrub == "on" {
                XCTAssertTrue(transport[..<boundary].contains { $0.paused == true })
            } else {
                XCTAssertFalse(transport[..<boundary].contains { $0.paused == true })
                if fullScreen {
                    XCTAssertTrue(transport[..<boundary].contains { $0.paused == false && ($0.ticks ?? 0) > 400_000_000 },
                                  "With Pause While Scrubbing off, the source must advance underneath the held cover.")
                }
            }
        }

        let previews = final.filter { $0.event == "preview" }
        if scrub == "disabled" {
            XCTAssertTrue(previews.isEmpty, "Disabled Trick Play should not fetch an image.")
        } else {
            XCTAssertFalse(previews.isEmpty, "The iPhone inline seekbar must request the selected Jellyfin sprite while held.")
            let expectedStatus = scrub == "unavailable" ? 404 : 200
            XCTAssertTrue(previews.allSatisfy { $0.item == item && $0.source == source && $0.status == expectedStatus && $0.authorized })
            if filmstrip {
                XCTAssertEqual(Set(previews.compactMap(\.sheet)), ["0.jpg", "1.jpg"])
                XCTAssertLessThanOrEqual(previews.count, 2, "Neighbors on the center sheet should reuse that sheet.")
            }
        }
        if filmstrip || fullScreen {
            tap(settings, in: app)
            XCTAssertTrue(layoutPicker.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertEqual(layoutPicker.value as? String, expectedLayout, "Closing playback must preserve this viewer’s layout.")
        }
    }

    @MainActor
    func testStockJellyfinIPhoneCompactPreviewSizePersistsForItsViewer() async throws {
        try await verifyStockJellyfinIPhoneCompactPreviewSettings(placement: false)
    }

    @MainActor
    func testStockJellyfinIPhoneCompactPreviewPlacementPersistsForItsViewer() async throws {
        try await verifyStockJellyfinIPhoneCompactPreviewSettings(placement: true)
    }

    @MainActor
    private func verifyStockJellyfinIPhoneCompactPreviewSettings(placement: Bool) async throws {
        let fixture = ProcessInfo.processInfo.environment
        let modeKey = placement ? "MOONFIN_IPHONE_PREVIEW_PLACEMENT" : "MOONFIN_IPHONE_PREVIEW_SIZE"
        guard let mode = fixture[modeKey], ["single", "filmstrip", "trailing"].contains(mode),
              let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"],
              let username = fixture["MOONFIN_BROWSE_SEARCH_USER"],
              let password = fixture["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let otherViewer = fixture["MOONFIN_IPHONE_PREVIEW_SIZE_USER"],
              let otherPassword = fixture["MOONFIN_IPHONE_PREVIEW_SIZE_PASSWORD"],
              let item = fixture["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = fixture["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let edition = fixture["MOONFIN_TV_PLAYBACK_INFO_CUT"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone compact storyboard settings fixture.")
        }
        continueAfterFailure = false

        struct Event: Decodable {
            let event: String
            let item: String
            let source: String?
            let session: String?
            let ticks: Int64?
            let method: String?
            let status: Int
            let sheet: String?
            let authorized: Bool
        }
        struct Receipt: Decodable { let events: [Event] }

        func exchange(_ route: String, method: String = "GET", expectedStatus: Int = 200) async throws -> Data {
            var request = URLRequest(url: address.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, expectedStatus)
            return data
        }

        func events() async throws -> [Event] {
            try JSONDecoder().decode(Receipt.self, from: await exchange("state")).events
        }

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES",
                               "-applyEDL", "YES", "-maximumBitrate", "0", "-playback.skipForwardSeconds", "15"]
        app.launch()
        defer { app.terminate() }

        let size = app.sliders["settings.videoTimeline.storyboard.size"]
        let distance = app.sliders["settings.videoTimeline.storyboard.distance"]
        let follow = app.switches["settings.videoTimeline.storyboard.follow"]
        let enabled = app.switches["settings.videoTimeline.enabled"]
        let trickPlay = app.switches["settings.videoTimeline.storyboard.enabled"]
        let layout = app.buttons["settings.videoTimeline.storyboard.layout"]
        let layoutName = mode == "filmstrip" ? "Filmstrip" : "Single Thumbnail"
        func signIn(_ name: String, password: String) {
            for (field, value) in [(app.textFields["login.address"], address.absoluteString),
                                   (app.textFields["login.username"], name),
                                   (app.secureTextFields["login.password"], password)] {
                tap(field, in: app)
                let existing = field.value as? String
                if existing != value { field.typeText(value) }
            }
            tap(app.buttons["login.signIn"], in: app)
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
            let sheet = app.sheets["Save Password?"]
            let postpone = sheet.buttons["Not Now"]
            if postpone.waitForExistence(timeout: 3) {
                postpone.tap()
                if !sheet.waitForNonExistence(timeout: 2), postpone.isHittable {
                    postpone.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                }
                XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
            }
        }

        func openTimeline() {
            tap(destination("Settings", in: app), in: app)
            if app.navigationBars["Video Timeline"].exists { return }
            let search = app.searchFields.firstMatch
            tap(search, in: app)
            search.typeText("video timeline")
            tap(app.buttons["settings.search.result.video-timeline"], in: app)
            XCTAssertTrue(enabled.waitForExistence(timeout: 6))
            if enabled.value as? String != "1" {
                tap(enabled.switches.firstMatch.exists ? enabled.switches.firstMatch : enabled, in: app)
            }
        }

        func relaunchViewer() {
            app.terminate()
            app.launch()
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
            openTimeline()
        }

        func shownPercentage(_ control: XCUIElement) -> Int? {
            (control.value as? String).flatMap { Int($0.filter(\.isNumber)) }
        }

        enum PreviewTarget: Equatable {
            case cut
            case leading
            case trailing
        }

        struct PreviewMeasurement {
            let track: CGRect
            let viewport: CGRect
            let tile: CGRect
        }

        func seconds(_ element: XCUIElement, label: Bool = false) -> Int? {
            let value = label ? element.label : element.value as? String
            let parts = value?.split(separator: ":").compactMap { Int($0) } ?? []
            return parts.count >= 2 ? parts.reduce(0) { $0 * 60 + $1 } : nil
        }

        func measurePreview(percent: Int, startRange: ClosedRange<Double>, sample: PreviewTarget = .cut,
                            distancePercent: Int? = nil) async throws -> PreviewMeasurement {
            let fraction: Double = switch sample {
            case .cut: 0.395
            case .leading: 0.105
            case .trailing: 0.72
            }
            let landing: ClosedRange<Int> = switch sample {
            case .cut: 30...32
            case .leading: 11...13
            case .trailing: 43...49
            }
            tap(destination("Search", in: app), in: app)
            let search = app.searchFields.firstMatch
            if !app.buttons["catalog.item.\(item)"].firstMatch.exists {
                tap(search, in: app)
                if search.value as? String != "Playback Diagnostics Fixture" {
                    search.typeText("Playback Diagnostics Fixture")
                }
            }
            tap(app.buttons["catalog.item.\(item)"].firstMatch, in: app)
            let version = app.buttons["detail.version"].firstMatch
            if (version.value as? String)?.contains(edition) != true {
                choose(edition, from: version, in: app)
            }
            XCTAssertTrue(awaitSelection(on: version, containing: edition))
            let play = app.buttons["detail.play"].firstMatch
            for _ in 0..<6 where !play.isHittable { app.swipeDown() }
            let before = try await events()
            tap(play, in: app)
            let slider = app.sliders["playback.videoTimeline.slider"]
            if !slider.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.6)).tap() }
            XCTAssertTrue(slider.waitForExistence(timeout: 10), app.debugDescription)
            let native = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause"))
            let nativePause = native.matching(NSPredicate(format: "label == %@", "Pause")).firstMatch
            let nativePlay = native.matching(NSPredicate(format: "label == %@", "Play")).firstMatch
            PlaybackChromeUITests.tapNativeTransport(nativePause, until: nativePlay, in: app)
            let initial = try XCTUnwrap(seconds(slider))
            let duration = try XCTUnwrap(seconds(app.staticTexts["playback.videoTimeline.belowRight"], label: true))
            XCTAssertEqual(duration, 64)
            let initialTraffic = try await events()
            let start = try XCTUnwrap(initialTraffic.dropFirst(before.count).first {
                $0.event == "start" && $0.item == item
            })
            XCTAssertEqual(start.source, source)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertTrue(start.authorized)
            let session = try XCTUnwrap(start.session)
            XCTAssertFalse(session.isEmpty)
            XCTAssertTrue(startRange.contains(Double(try XCTUnwrap(start.ticks)) / 10_000_000))
            XCTAssertTrue(initialTraffic.dropFirst(before.count).contains {
                $0.event == "edl" && $0.source == source && $0.status == 200 && $0.authorized
            })
            let track = slider.frame
            let viewport = app.frame
            let closeControl = app.buttons["playback-close"]
            XCTAssertTrue(closeControl.isHittable)
            XCTAssertTrue(nativePlay.isHittable)
            let closeFrame = closeControl.frame
            let transportFrame = nativePlay.frame
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let thumb = origin.withOffset(CGVector(dx: track.minX + Double(initial) / Double(duration) * track.width, dy: track.midY))
            let target = origin.withOffset(CGVector(dx: track.minX + fraction * track.width, dy: track.midY))
            _ = try await exchange("inline-scrub/arm", method: "POST", expectedStatus: 202)
            thumb.press(forDuration: 0.1, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 6)
            let png = try await exchange(sample == .cut ? "inline-scrub/1" : "inline-scrub/3")
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            let position: String = switch sample {
            case .cut: distancePercent.map { "distance \($0)%" } ?? "cut"
            case .leading: "left edge"
            case .trailing: "right edge"
            }
            attachment.name = "Jellyfin iPhone \(layoutName) at \(percent)% \(position)"
            attachment.lifetime = .keepAlways
            add(attachment)
            let image = try XCTUnwrap(UIImage(data: png)?.cgImage)

            func pixels(in rect: CGRect) throws -> (data: [UInt8], width: Int, height: Int) {
                let scale = Double(image.width) / viewport.width
                let cropped = try XCTUnwrap(image.cropping(to: CGRect(
                    x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale
                ).integral))
                let width = Int(rect.width)
                let height = Int(rect.height)
                var data = [UInt8](repeating: 0, count: width * height * 4)
                try data.withUnsafeMutableBytes { buffer in
                    let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                        bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                    context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
                }
                return (data, width, height)
            }

            let bottomReserve = min(150, viewport.height / 5)
            let region = CGRect(x: 0, y: track.maxY, width: viewport.width,
                                height: placement ? viewport.maxY - bottomReserve - track.maxY + 2 : 150)
            let preview = try pixels(in: region)
            let expectedWidth = track.width * (0.5 + Double(percent - 10) / 90 * 1.5) / 2
            var longest = 0
            var tileX = 0
            var top = preview.height
            var tileRows = 0
            for row in 0..<preview.height {
                var run = 0
                var coloredPixels = 0
                for column in 0..<preview.width {
                    let index = (row * preview.width + column) * 4
                    let red = preview.data[index]
                    let green = preview.data[index + 1]
                    let blue = preview.data[index + 2]
                    let matches: Bool = switch sample {
                    case .cut: red < 65 && green > 150 && blue < 65
                    case .leading: red > 150 && green < 65 && blue < 65
                    case .trailing: red < 65 && green > 150 && blue > 150
                    }
                    if matches { coloredPixels += 1 }
                    run = matches ? run + 1 : 0
                    if run > longest {
                        longest = run
                        tileX = column - run + 1
                    }
                }
                if coloredPixels > 15 {
                    top = min(top, row)
                    tileRows += 1
                }
            }
            let tile = CGRect(x: tileX, y: Int(region.minY) + top, width: longest, height: tileRows)
            print("Jellyfin iPhone \(layoutName) \(percent)%: tile \(tile), track \(track), picture \(viewport)")
            XCTAssertEqual(tile.width, expectedWidth, accuracy: 12)
            XCTAssertEqual(tile.height, expectedWidth * 9 / 16, accuracy: 14)
            for (frame, name, minimum) in [(closeFrame, "Close", 15), (transportFrame, "Play", 120)] {
                XCTAssertFalse(frame.isEmpty)
                let glyph = try pixels(in: frame.insetBy(dx: frame.width * 0.2, dy: frame.height * 0.2))
                let whitePixels = stride(from: 0, to: glyph.data.count, by: 4).filter {
                    min(glyph.data[$0], min(glyph.data[$0 + 1], glyph.data[$0 + 2])) > 215
                }.count
                print("Jellyfin iPhone \(layoutName) \(percent)% \(name) glyph: \(whitePixels) white pixels")
                XCTAssertGreaterThan(whitePixels, minimum, "\(name) must stay readable over the compact storyboard.")
            }

            let landed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard slider.exists, let time = seconds(slider) else { return false }
                return landing.contains(time)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [landed], timeout: 6), .completed)
            let releasedSecond = try XCTUnwrap(seconds(slider))
            XCTAssertTrue(nativePlay.exists)
            XCTAssertFalse(app.images["playback.videoTimeline.storyboard"].exists)
            app.revealPlayerCloseControl().coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(play.waitForExistence(timeout: 6))
            XCTAssertTrue(awaitSelection(on: version, containing: edition))

            let deadline = ContinuousClock.now + .seconds(8)
            var traffic = Array(try await events().dropFirst(before.count))
            while !traffic.contains(where: { $0.event == "stop" && $0.session == session }), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(120))
                traffic = Array(try await events().dropFirst(before.count))
            }
            let stops = traffic.filter { $0.event == "stop" && $0.item == item }
            XCTAssertEqual(stops.count, 1)
            let stop = try XCTUnwrap(stops.first)
            XCTAssertEqual(stop.session, session)
            XCTAssertTrue(stop.authorized)
            XCTAssertEqual(stop.status, 204)
            XCTAssertEqual(stop.source, source)
            let expectedOriginalSecond: Double = switch sample {
            case .cut: 31
            case .leading: 12
            case .trailing: Double(releasedSecond)
            }
            XCTAssertEqual(Double(try XCTUnwrap(stop.ticks)) / 10_000_000, expectedOriginalSecond,
                           accuracy: sample == .trailing ? 1 : 0.7)
            let previews = traffic.filter { $0.event == "preview" }
            XCTAssertFalse(previews.isEmpty)
            XCTAssertTrue(previews.allSatisfy { $0.item == item && $0.source == source && $0.status == 200 && $0.authorized })
            let expectedSheets: Set<String> = switch sample {
            case .cut: mode == "filmstrip" ? ["0.jpg", "1.jpg"] : ["0.jpg"]
            case .leading: ["0.jpg"]
            case .trailing: ["1.jpg"]
            }
            XCTAssertEqual(Set(previews.compactMap(\.sheet)), expectedSheets)
            return PreviewMeasurement(track: track, viewport: viewport, tile: tile)
        }

        signIn(username, password: password)
        openTimeline()
        XCTAssertTrue(size.waitForExistence(timeout: 4), "Jellyfin iPhone compact layouts need Preview Size.")
        XCTAssertEqual(shownPercentage(size), 30)
        if placement {
            XCTAssertTrue(distance.waitForExistence(timeout: 4), "Jellyfin iPhone compact layouts need Distance From Seekbar.")
            XCTAssertTrue(follow.waitForExistence(timeout: 4), "Jellyfin iPhone compact layouts need Follow Scrub Position.")
            XCTAssertEqual(shownPercentage(distance), 0)
            XCTAssertEqual(follow.value as? String, "1")
        }
        if mode == "trailing" {
            for _ in 0..<3 where !size.isHittable { app.swipeUp() }
            size.adjust(toNormalizedSliderPosition: 0.6)
            let percent = try XCTUnwrap(shownPercentage(size))
            XCTAssertTrue((55...75).contains(percent) && percent.isMultiple(of: 5))
            let trailing = try await measurePreview(percent: percent, startRange: 49...51, sample: .trailing)
            XCTAssertEqual(trailing.tile.maxX, trailing.track.maxX, accuracy: 6,
                           "A following preview must clamp to the trailing edge.")
            return
        }
        choose("Full Screen", from: layout, in: app)
        XCTAssertTrue(size.waitForNonExistence(timeout: 4))
        XCTAssertFalse(distance.exists)
        XCTAssertFalse(follow.exists)
        tap(trickPlay.switches.firstMatch.exists ? trickPlay.switches.firstMatch : trickPlay, in: app)
        XCTAssertFalse(size.exists)
        XCTAssertFalse(distance.exists)
        XCTAssertFalse(follow.exists)
        tap(trickPlay.switches.firstMatch.exists ? trickPlay.switches.firstMatch : trickPlay, in: app)
        if mode == "filmstrip" { choose(layoutName, from: layout, in: app) }
        XCTAssertEqual(shownPercentage(size), 30)
        let initial = try await measurePreview(percent: 30, startRange: 49...51, sample: placement ? .leading : .cut)
        if placement {
            XCTAssertEqual(initial.tile.minX, initial.track.minX, accuracy: 7, "The following tile clamps at the leading edge.")
        }

        openTimeline()
        let adjustable = placement ? distance : size
        for _ in 0..<3 where !adjustable.isHittable { app.swipeUp() }
        adjustable.adjust(toNormalizedSliderPosition: placement ? 0.75 : 0.5)
        let configured = try XCTUnwrap(shownPercentage(adjustable))
        XCTAssertTrue((placement ? 65...85 : 50...60).contains(configured) && configured.isMultiple(of: 5))
        if placement {
            tap(follow.switches.firstMatch.exists ? follow.switches.firstMatch : follow, in: app)
            XCTAssertEqual(follow.value as? String, "0")
        }
        relaunchViewer()
        XCTAssertEqual(shownPercentage(adjustable), configured, "Relaunch the same viewer and retain the setting.")
        XCTAssertEqual(layout.value as? String, layoutName)
        if placement {
            XCTAssertEqual(follow.value as? String, "0")
            XCTAssertEqual(shownPercentage(size), 30)
        }
        let updated = try await measurePreview(percent: placement ? 30 : configured,
                                               startRange: placement ? 11...51 : 30...51,
                                               distancePercent: placement ? configured : nil)
        if placement {
            XCTAssertEqual(updated.tile.midX, updated.track.midX, accuracy: 6, "A fixed preview stays centered on the seekbar.")
            XCTAssertEqual(updated.tile.width, initial.tile.width, accuracy: 6)
            XCTAssertEqual(updated.tile.height, initial.tile.height, accuracy: 8)
            openTimeline()
            for _ in 0..<3 where !distance.isHittable { app.swipeUp() }
            distance.adjust(toNormalizedSliderPosition: 1)
            XCTAssertEqual(shownPercentage(distance), 100)
            relaunchViewer()
            XCTAssertEqual(shownPercentage(distance), 100)
            XCTAssertEqual(follow.value as? String, "0")
            let farthest = try await measurePreview(percent: 30, startRange: 11...51, distancePercent: 100)
            XCTAssertEqual(farthest.tile.midX, farthest.track.midX, accuracy: 6)
            XCTAssertEqual(farthest.tile.width, initial.tile.width, accuracy: 6)
            XCTAssertEqual(farthest.tile.height, initial.tile.height, accuracy: 8)
            let maximumTravel = farthest.tile.minY - initial.tile.minY
            let measuredTravel = updated.tile.minY - initial.tile.minY
            let expectedTravel = CGFloat(configured) / 100 * maximumTravel
            print("Jellyfin iPhone \(layoutName) distance \(configured)%: \(measuredTravel)pt of \(maximumTravel)pt maximum, expected \(expectedTravel)pt")
            XCTAssertGreaterThan(maximumTravel, 80)
            XCTAssertLessThanOrEqual(maximumTravel, initial.track.width + 3)
            XCTAssertEqual(measuredTravel, expectedTravel, accuracy: 4)
            let viewportLimit = initial.viewport.maxY - min(150, initial.viewport.height / 5)
            XCTAssertLessThanOrEqual(farthest.tile.maxY, viewportLimit + 2)
        } else {
            XCTAssertGreaterThan(updated.tile.width, initial.tile.width + 45)
        }

        openTimeline()
        tap(app.navigationBars["Video Timeline"].buttons.firstMatch, in: app)
        tap(app.buttons["Switch or Add Account"].firstMatch, in: app)
        signIn(otherViewer, password: otherPassword)
        openTimeline()
        if mode == "filmstrip" { choose(layoutName, from: layout, in: app) }
        XCTAssertEqual(shownPercentage(size), 30, "A second ordinary Jellyfin viewer gets the pinned size default.")
        if placement {
            XCTAssertEqual(shownPercentage(distance), 0, "A second viewer gets the pinned zero distance.")
            XCTAssertEqual(follow.value as? String, "1", "A second viewer gets the pinned Follow preference.")
        }
    }

    @MainActor
    func testStockPlexTimelineShowsTheExactPartPreviewAndSeeksAcrossTheTitle() async throws {
        try await verifyStockPlexTimelinePreview(mode: .single)
    }

    @MainActor
    func testStockPlexFilmstripShowsExactAdjacentFilePreviews() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_STOCK_PLEX_TIMELINE_FILMSTRIP"] == "YES" else {
            throw XCTSkip("Run the disposable Plex fixture in Filmstrip mode.")
        }
        try await verifyStockPlexTimelinePreview(mode: .filmstrip)
    }

    @MainActor
    func testStockPlexFullScreenPreviewFitsAboveThePictureAndBelowNativeTransport() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_STOCK_PLEX_TIMELINE_FULL_SCREEN"] == "YES" else {
            throw XCTSkip("Run the disposable Plex fixture in Full Screen mode.")
        }
        try await verifyStockPlexTimelinePreview(mode: .fullScreen)
    }

    @MainActor
    func testStockPlexPauseWhileScrubbingPreservesTheOriginalTransportState() async throws {
        guard let setting = ProcessInfo.processInfo.environment["MOONFIN_STOCK_PLEX_TIMELINE_SCRUB_PAUSE"],
              let policy = StockPlexScrubPausePolicy(rawValue: setting) else {
            throw XCTSkip("Run the disposable Plex fixture with its moving source marker.")
        }
        try await verifyStockPlexTimelinePreview(mode: .single, scrubPause: policy)
    }

    @MainActor
    func testStockPlexCompactPreviewLayoutPersistsAndRendersInThePlayer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_STOCK_PLEX_TIMELINE_COMPACT_LAYOUT"] == "YES" else {
            throw XCTSkip("Run the disposable stock Plex fixture with its compact preview layout options.")
        }
        let mode: StockPlexPreviewMode = environment["MOONFIN_STOCK_PLEX_TIMELINE_FILMSTRIP"] == "YES" ? .filmstrip : .single
        try await verifyStockPlexTimelinePreview(mode: mode, customizeLayout: true)
    }

    private enum StockPlexScrubPausePolicy: String {
        case on, off
    }

    private enum StockPlexPreviewMode {
        case single, filmstrip, fullScreen

        var pickerValue: String {
            switch self {
            case .single: "Single Thumbnail"
            case .filmstrip: "Filmstrip"
            case .fullScreen: "Full Screen"
            }
        }
    }

    @MainActor
    private func configureStockPlexCompactPreview(in app: XCUIApplication, mode: StockPlexPreviewMode) throws -> Int {
        func openTimelineSettings() {
            tap(destination("Settings", in: app), in: app)
            let search = app.searchFields.firstMatch
            tap(search, in: app)
            search.typeText("video timeline")
            tap(app.buttons["settings.search.result.video-timeline"], in: app)
        }

        let style = app.buttons["settings.videoTimeline.plexPreviewStyle"]
        func select(_ selection: StockPlexPreviewMode) {
            for _ in 0..<3 where !style.isHittable { app.swipeDown() }
            tap(style, in: app)
            tap(app.buttons[selection.pickerValue].firstMatch, in: app)
            XCTAssertEqual(style.value as? String, selection.pickerValue)
        }

        func adjust(_ slider: XCUIElement, to position: CGFloat, initial: Int, minimum: Int,
                    target: ClosedRange<Int>) throws -> (String, Int) {
            func percentage() -> Int? {
                (slider.value as? String).flatMap { Int($0.filter(\.isNumber)) }
            }
            func reachesTarget() -> Bool {
                let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    guard let percent = percentage() else { return false }
                    return target.contains(percent) && percent.isMultiple(of: 5)
                }, object: nil)
                return XCTWaiter.wait(for: [expectation], timeout: 3) == .completed
            }

            XCTAssertEqual(percentage(), initial)
            for _ in 0..<3 where !slider.isHittable { app.swipeUp() }
            slider.adjust(toNormalizedSliderPosition: position)
            if !reachesTarget() {
                let fraction = CGFloat((percentage() ?? initial) - minimum) / CGFloat(100 - minimum)
                let thumb = slider.coordinate(withNormalizedOffset: CGVector(dx: min(0.96, max(0.04, fraction)), dy: 0.5))
                let destination = slider.coordinate(withNormalizedOffset: CGVector(dx: position, dy: 0.5))
                thumb.press(forDuration: 0.1, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0.3)
                XCTAssertTrue(reachesTarget(), "Expected a nondefault slider step in \(target), got \(String(describing: slider.value)).")
            }
            return (try XCTUnwrap(slider.value as? String), try XCTUnwrap(percentage()))
        }

        openTimelineSettings()
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        XCTAssertEqual(style.value as? String, StockPlexPreviewMode.single.pickerValue)
        if mode != .single { select(mode) }
        let size = app.sliders["settings.videoTimeline.storyboard.size"]
        XCTAssertTrue(size.waitForExistence(timeout: 5), "Plex compact previews should expose Preview Size.")
        let (savedSize, sizePercent) = try adjust(size, to: 0.56, initial: 30, minimum: 10, target: 50...80)
        let distance = app.sliders["settings.videoTimeline.storyboard.distance"]
        XCTAssertTrue(distance.waitForExistence(timeout: 5))
        let (savedDistance, _) = try adjust(distance, to: 0.50, initial: 0, minimum: 0, target: 35...70)
        let follow = app.switches["settings.videoTimeline.storyboard.follow"]
        XCTAssertTrue(follow.waitForExistence(timeout: 5))
        XCTAssertEqual(follow.value as? String, "1")
        for _ in 0..<3 where !follow.isHittable { app.swipeUp() }
        follow.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let centered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: follow)
        XCTAssertEqual(XCTWaiter.wait(for: [centered], timeout: 5), .completed)

        select(.fullScreen)
        XCTAssertTrue(size.waitForNonExistence(timeout: 5))
        XCTAssertFalse(distance.exists)
        XCTAssertFalse(follow.exists)
        XCTAssertEqual(app.switches["settings.videoTimeline.pauseWhileScrubbing"].value as? String, "1")
        select(mode)
        app.terminate()
        app.launch()
        openTimelineSettings()
        XCTAssertEqual(style.value as? String, mode.pickerValue)
        XCTAssertEqual(size.value as? String, savedSize)
        XCTAssertEqual(distance.value as? String, savedDistance)
        XCTAssertEqual(follow.value as? String, "0")
        return sizePercent
    }

    @MainActor
    private func verifyStockPlexTimelinePreview(mode: StockPlexPreviewMode,
                                                scrubPause: StockPlexScrubPausePolicy? = nil,
                                                customizeLayout: Bool = false) async throws {
        let filmstrip = mode == .filmstrip
        let fullScreen = mode == .fullScreen
        let environment = ProcessInfo.processInfo.environment
        guard let endpoint = environment["MOONFIN_STOCK_PLEX_TIMELINE_URL"].flatMap(URL.init(string:)),
              let inspector = environment["MOONFIN_STOCK_PLEX_TIMELINE_INSPECTOR"].flatMap(URL.init(string:)),
              endpoint.scheme == "http", endpoint.host == "127.0.0.1",
              inspector.scheme == "http", inspector.host == "127.0.0.1" else {
            throw XCTSkip("Run the disposable stock Plex indexed preview fixture.")
        }
        continueAfterFailure = false
        let capped = environment["MOONFIN_STOCK_PLEX_TIMELINE_DIRECT"] != "YES"
        struct Title: Decodable {
            let item: String
            let parts: [Int]
            let offset: Int
            let duration: Int
        }
        let (metadata, _) = try await URLSession.shared.data(from: inspector.appending(path: "fixture/title"))
        let title = try JSONDecoder().decode(Title.self, from: metadata)
        XCTAssertEqual(title.parts.count, 2)
        let app = XCUIApplication()
        let profile = "plex|\(endpoint.absoluteString)|plex-stock-timeline"
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", profile, "-alwaysAuthenticateSavedProfiles", "NO",
                               "-mergeOpenServerLibraries", "NO", "-resumePlayback", "YES"]
        app.launchArguments += ["-maximumBitrate", capped ? "8000000" : "0"]
        if filmstrip { app.launchArguments += ["-playback.skipForwardSeconds", "60"] }
        app.launch()
        let compactSize: Int?
        if customizeLayout {
            compactSize = try configureStockPlexCompactPreview(in: app, mode: mode)
        } else {
            compactSize = nil
        }
        if !customizeLayout, (scrubPause == nil && (!capped || mode != .single)) || scrubPause == .off {
            tap(destination("Settings", in: app), in: app)
            let search = app.searchFields.firstMatch
            tap(search, in: app)
            search.typeText("video timeline")
            tap(app.buttons["settings.search.result.video-timeline"], in: app)
            let preview = app.switches["settings.videoTimeline.plexSeekPreview"]
            XCTAssertTrue(preview.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(preview.value as? String, "1")
            if scrubPause == nil {
                let control = preview.switches.firstMatch
                tap(control.exists ? control : preview, in: app)
                XCTAssertEqual(preview.value as? String, "0")
                tap(control.exists ? control : preview, in: app)
                XCTAssertEqual(preview.value as? String, "1")
            }
            if scrubPause == .off {
                let pause = app.switches["settings.videoTimeline.pauseWhileScrubbing"]
                XCTAssertTrue(pause.waitForExistence(timeout: 5), "The Plex profile needs Pause While Scrubbing.")
                XCTAssertEqual(pause.value as? String, "1")
                let control = pause.switches.firstMatch
                tap(control.exists ? control : pause, in: app)
                XCTAssertEqual(pause.value as? String, "0")
            }
            if mode != .single {
                let style = app.buttons["settings.videoTimeline.plexPreviewStyle"]
                XCTAssertTrue(style.waitForExistence(timeout: 5), "Plex needs a preview layout picker.")
                XCTAssertEqual(style.value as? String, "Single Thumbnail")
                tap(style, in: app)
                let choice = app.buttons[mode.pickerValue].firstMatch
                XCTAssertTrue(choice.waitForExistence(timeout: 5), "Plex needs the \(mode.pickerValue) preview layout.")
                tap(choice, in: app)
                XCTAssertEqual(style.value as? String, mode.pickerValue)
            }
            app.terminate()
            app.launch()
        }
        tap(destination("Home", in: app), in: app)
        tap(app.buttons["catalog.item.\(title.item)"].firstMatch, in: app)
        let play = app.buttons["detail.play"]
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)

        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.6))
        let slider = app.sliders["playback.videoTimeline.slider"]
        if !slider.exists { picture.tap() }
        XCTAssertTrue(slider.waitForExistence(timeout: 8))
        let nativePause = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Pause")).firstMatch
        let nativePlay = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Play")).firstMatch
        func pauseTransport() {
            if !nativePause.isHittable { picture.tap() }
            let transport: XCUICoordinate
            if UIDevice.current.userInterfaceIdiom == .pad {
                XCTAssertTrue(nativePause.waitForExistence(timeout: 5))
                let frame = nativePause.frame
                XCTAssertFalse(frame.isEmpty)
                transport = app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
            } else {
                transport = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            }
            transport.tap()
            if !nativePlay.waitForExistence(timeout: 2), nativePause.isHittable { transport.tap() }
            XCTAssertTrue(nativePlay.waitForExistence(timeout: 5))
        }
        if scrubPause == nil { pauseTransport() }

        let totalSeconds = Double(title.duration) / 1_000
        func seconds(_ text: String?) -> Int? {
            let units = text?.split(separator: ":").compactMap { Int($0) } ?? []
            return units.count >= 2 ? units.reduce(0) { $0 * 60 + $1 } : nil
        }
        let total = app.staticTexts["playback.videoTimeline.belowRight"]
        XCTAssertEqual(seconds(total.label), Int(totalSeconds))
        let initial = try XCTUnwrap(seconds(slider.value as? String))
        XCTAssertGreaterThanOrEqual(initial, 63)
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertLessThan(initial, Int(totalSeconds))
        } else {
            XCTAssertLessThan(initial, title.offset / 1_000)
        }

        func advances(from earlier: Int) -> XCTNSPredicateExpectation {
            XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard slider.exists, let now = seconds(slider.value as? String) else { return false }
                return now > earlier
            }, object: nil)
        }
        func waitForAdvancingClock(from earlier: Int, attempts: Int) -> Bool {
            for _ in 0..<attempts {
                if !slider.exists { picture.tap() }
                if XCTWaiter.wait(for: [advances(from: earlier)], timeout: 2.5) == .completed { return true }
            }
            return false
        }
        if scrubPause != nil {
            XCTAssertTrue(waitForAdvancingClock(from: initial, attempts: 6),
                          "The stock video must be playing before starting the first scrub.")
        }

        func rgbPixels(_ image: CGImage, width: Int, height: Int) throws -> [UInt8] {
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            try rgba.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return rgba
        }

        func cropped(_ image: CGImage, within region: CGRect) throws -> CGImage {
            let scaleX = Double(image.width) / app.frame.width
            let scaleY = Double(image.height) / app.frame.height
            return try XCTUnwrap(image.cropping(to: CGRect(x: region.minX * scaleX, y: region.minY * scaleY,
                width: region.width * scaleX, height: region.height * scaleY).integral))
        }

        func isPreviewColor(_ pixels: [UInt8], at index: Int, yellow: Bool) -> Bool {
            let red = Int(pixels[index]), green = Int(pixels[index + 1]), blue = Int(pixels[index + 2])
            let bright = fullScreen ? 80 : 170
            if yellow {
                let yellowFrame = red > bright && green > bright && abs(red - green) < 45 && blue < 65
                let maroonFrame = red >= (fullScreen ? 45 : 100) && green < 40 && blue < 40
                return yellowFrame || ((filmstrip || fullScreen || scrubPause != nil) && maroonFrame)
            }
            return red < 65 && green > bright && blue > bright && abs(green - blue) < 45
        }

        func previewPixels(_ image: CGImage, within region: CGRect, yellow: Bool) throws -> Int {
            let pixels = try rgbPixels(cropped(image, within: region), width: 128, height: 64)
            return stride(from: 0, to: pixels.count, by: 4).filter { isPreviewColor(pixels, at: $0, yellow: yellow) }.count
        }

        func verifyCompactTile(_ image: CGImage, within region: CGRect, track: CGRect, target: Double,
                               yellow: Bool, sizePercent: Int) throws {
            let width = Int(region.width.rounded())
            let height = Int(region.height.rounded())
            let pixels = try rgbPixels(cropped(image, within: region), width: width, height: height)
            var bounds = CGRect.null
            let center = Int(track.midX - region.minX)
            for row in 0..<height {
                func matches(_ x: Int) -> Bool {
                    isPreviewColor(pixels, at: (row * width + x) * 4, yellow: yellow)
                }
                guard matches(center) else { continue }
                var left = center
                var right = center
                while left > 0, matches(left - 1) { left -= 1 }
                while right + 1 < width, matches(right + 1) { right += 1 }
                let span = right - left + 1
                guard span > 30, CGFloat(span) <= track.width + 5 else { continue }
                bounds = bounds.union(CGRect(x: left, y: row, width: span, height: 1))
            }
            XCTAssertFalse(bounds.isNull, "The exact stock file should render its picture across the center of the track.")
            bounds = bounds.offsetBy(dx: region.minX, dy: region.minY)
            print("Plex \(mode.pickerValue) compact pixels \(bounds), seek track \(track)")
            let expectedWidth = track.width * (0.5 + CGFloat(sizePercent - 10) / 90 * 1.5) / 2
            XCTAssertEqual(bounds.width, expectedWidth, accuracy: 12, "The saved size should enlarge the rendered tile.")
            XCTAssertEqual(bounds.height / bounds.width, 9.0 / 16.0, accuracy: 0.08)
            XCTAssertGreaterThan(bounds.minY - track.maxY, 55, "The saved distance must leave a visible gap below the seekbar.")
            XCTAssertLessThan(bounds.maxY, app.frame.maxY)
            XCTAssertEqual(bounds.midX, track.midX, accuracy: 7, "With Follow Scrub Position off, the tile stays centered.")
            XCTAssertGreaterThan(abs(bounds.midX - (track.minX + target * track.width)), 20)
        }

        func verifyCover(_ image: CGImage, yellow: Bool, nativeTransport: CGRect, close: CGRect) throws {
            let width = 128
            let height = Int((Double(image.height) / Double(image.width) * Double(width)).rounded())
            let pixels = try rgbPixels(image, width: width, height: height)
            let colorRows = (0..<height).filter { row in
                let colorWidth = (0..<width).filter { column in
                    isPreviewColor(pixels, at: (row * width + column) * 4, yellow: yellow)
                }.count
                return colorWidth >= 3 * width / 4
            }
            let first = try XCTUnwrap(colorRows.first)
            let last = try XCTUnwrap(colorRows.last)
            XCTAssertEqual(Double(last - first + 1) / Double(width), 9.0 / 16.0, accuracy: 0.065,
                           "The full preview must aspect-fit the authored 16:9 picture in portrait.")
            XCTAssertEqual(Double(first + last) / 2, Double(height) / 2, accuracy: 8,
                           "The upper and lower letterboxes must center the preview in the picture bounds.")
            for row in [max(0, first - 8), min(height - 1, last + 8)] {
                let margin = (row * width + 4) * 4
                XCTAssertLessThan(max(pixels[margin], max(pixels[margin + 1], pixels[margin + 2])), 35,
                                  "The aspect-fit preview must leave black outside the picture.")
            }
            for (name, frame) in [("native Play", nativeTransport), ("Close", close)] {
                let region = frame.insetBy(dx: frame.width * 0.12, dy: frame.height * 0.12)
                let icon = try rgbPixels(cropped(image, within: region), width: 48, height: 48)
                let whites = stride(from: 0, to: icon.count, by: 4).filter { index in
                    icon[index] > 215 && icon[index + 1] > 215 && icon[index + 2] > 215
                }.count
                XCTAssertGreaterThan(whites, 30, "The \(name) control must remain visibly above the preview.")
            }
        }

        func movingMarkerWhitePixels(_ image: CGImage) throws -> Int {
            let pictureHeight = app.frame.width * 9 / 16
            let region = CGRect(x: app.frame.width * 0.127, y: app.frame.midY + pictureHeight * 0.246,
                                width: app.frame.width * 0.247, height: pictureHeight * 0.105)
            let pixels = try rgbPixels(cropped(image, within: region), width: 96, height: 40)
            return stride(from: 0, to: pixels.count, by: 4).filter { index in
                let red = Int(pixels[index]), green = Int(pixels[index + 1]), blue = Int(pixels[index + 2])
                return red > 125 && green > 125 && blue > 125 && abs(red - green) < 22 && abs(green - blue) < 22
            }.count
        }

        let forwardTarget = UIDevice.current.userInterfaceIdiom == .pad ? 0.84 : 0.77
        let checks: [(String, Double, Bool, Int)] = [("forward", forwardTarget, true, title.parts[1]),
                                                      ("backward", 0.42, false, title.parts[0])]
        let startsInSecondFile = UIDevice.current.userInterfaceIdiom == .pad && initial >= title.offset / 1_000
        let orderedChecks = startsInSecondFile ? Array(checks.reversed()) : checks
        for (index, (phase, target, yellow, expectedPart)) in orderedChecks.enumerated() {
            let wasPlaying = index == 0
            if scrubPause != nil && !wasPlaying { pauseTransport() }
            let current = try XCTUnwrap(seconds(slider.value as? String))
            let frame = slider.frame
            let nativeTransportFrame = fullScreen ? nativePlay.frame : .zero
            let closeFrame = fullScreen ? app.buttons["playback-close"].frame : .zero
            var arm = URLRequest(url: inspector.appending(path: "fixture/arm/\(phase)"))
            arm.httpMethod = "POST"
            let (_, armReply) = try await URLSession.shared.data(for: arm)
            XCTAssertEqual((armReply as? HTTPURLResponse)?.statusCode, 202)
            let zero = app.coordinate(withNormalizedOffset: .zero)
            let start = zero.withOffset(CGVector(dx: frame.minX + Double(current) / totalSeconds * frame.width, dy: frame.midY))
            let end = zero.withOffset(CGVector(dx: frame.minX + target * frame.width, dy: frame.midY))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 6)
            let (imageBytes, imageResponse) = try await URLSession.shared.data(from: inspector.appending(path: "fixture/capture/\(phase)"))
            XCTAssertEqual((imageResponse as? HTTPURLResponse)?.statusCode, 200, "Expected a real captured preview for \(phase).")
            let screenshot = try XCTUnwrap(UIImage(data: imageBytes)?.cgImage)
            let attachment = XCTAttachment(data: imageBytes, uniformTypeIdentifier: "public.png")
            attachment.name = "Plex \(phase) preview while dragging"
            attachment.lifetime = .keepAlways
            add(attachment)
            let previewHeight = customizeLayout ? min(520, app.frame.maxY - frame.minY) : 175
            let previewArea = CGRect(x: 0, y: frame.minY, width: app.frame.width, height: previewHeight)
            if fullScreen {
                try verifyCover(screenshot, yellow: yellow, nativeTransport: nativeTransportFrame, close: closeFrame)
            } else if let compactSize {
                try verifyCompactTile(screenshot, within: previewArea, track: frame, target: target,
                                      yellow: yellow, sizePercent: compactSize)
            } else {
                XCTAssertGreaterThan(try previewPixels(screenshot, within: previewArea, yellow: yellow), 60,
                                     "The rendered preview must come from the target file.")
            }
            if let scrubPause {
                var motion = [try movingMarkerWhitePixels(screenshot)]
                for index in 1...3 {
                    let url = inspector.appending(path: "fixture/motion/\(phase)/\(index)")
                    let (bytes, response) = try await URLSession.shared.data(from: url)
                    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                    motion.append(try movingMarkerWhitePixels(XCTUnwrap(UIImage(data: bytes)?.cgImage)))
                }
                let shift = try XCTUnwrap(motion.max()) - XCTUnwrap(motion.min())
                print("Plex moving marker during \(phase), preference \(scrubPause.rawValue): \(motion)")
                if scrubPause == .on || !wasPlaying {
                    XCTAssertLessThan(shift, 25, "The actual video must remain paused while scrubbing.")
                } else {
                    XCTAssertGreaterThan(shift, 100, "The actual video must move when pause while scrubbing is off.")
                }
            }
            let requestPath = filmstrip ? "fixture/preview-requests/\(phase)" : "fixture/preview-requests"
            let (requestBytes, _) = try await URLSession.shared.data(from: inspector.appending(path: requestPath))
            let requests = try JSONDecoder().decode([[Int]].self, from: requestBytes)
            if filmstrip {
                XCTAssertGreaterThan(try previewPixels(screenshot, within: previewArea, yellow: !yellow), 60,
                                     "The adjacent tile must render pixels from the other file simultaneously.")
                let fileOne = requests.filter { $0.count == 2 && $0[0] == title.parts[0] }
                let fileTwo = requests.filter { $0.count == 2 && $0[0] == title.parts[1] }
                XCTAssertTrue(fileOne.contains { earlier in
                    fileTwo.contains { later in abs(title.offset + later[1] - earlier[1] - 60_000) <= 1 }
                }, "Neighbors must resolve from the same whole-title time at the configured 60-second interval.")
            }
            let receipt = try XCTUnwrap(requests.last { $0.count == 2 && $0[0] == expectedPart && (filmstrip || fullScreen || scrubPause != nil || $0[1] >= 10_000) })
            let heldTarget = Double(receipt[1] + (yellow ? title.offset : 0)) / 1_000
            let landed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard slider.exists, let elapsed = seconds(slider.value as? String) else { return false }
                return yellow ? elapsed > title.offset / 1_000 && elapsed < Int(totalSeconds)
                              : elapsed > 0 && elapsed < title.offset / 1_000
            }, object: nil)
            let landing = XCTWaiter.wait(for: [landed], timeout: 10)
            let elapsed = slider.exists ? seconds(slider.value as? String) : nil
            print("Indexed Plex \(phase) committed source clock \(String(describing: elapsed)), held source clock \(heldTarget)")
            XCTAssertEqual(landing, .completed, "The committed seek from \(current) must land on the selected full movie clock. Displayed \(String(describing: elapsed)).")
            XCTAssertEqual(seconds(total.label), Int(totalSeconds))
            XCTAssertFalse(app.images["playback.videoTimeline.storyboard"].exists)
            XCTAssertFalse(app.images["playback.videoTimeline.storyboard.full"].exists)
            if scrubPause != nil || customizeLayout {
                let current = try XCTUnwrap(elapsed)
                if wasPlaying, scrubPause != nil {
                    XCTAssertTrue(waitForAdvancingClock(from: current, attempts: 4),
                                  "A playing video's original source clock must resume after the seek.")
                } else {
                    let movement = advances(from: current)
                    movement.isInverted = true
                    XCTAssertEqual(XCTWaiter.wait(for: [movement], timeout: 2.5), .completed,
                                   "An already-paused video's original source clock must stay paused after the seek.")
                }
            }
        }
        let close = app.buttons["playback-close"]
        if !close.isHittable { picture.tap() }
        tap(close, in: app)
        let details = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [details], timeout: 5), .completed)
    }

}
#endif
