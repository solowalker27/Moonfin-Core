import Foundation
import XCTest

#if os(iOS)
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
        XCTAssertFalse(app.buttons["playback-close"].exists)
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
        XCTAssertTrue(app.buttons["playback-close"].waitForExistence(timeout: 8), app.debugDescription)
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

        let close = app.buttons["playback-close"]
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
        let close = app.buttons["playback-close"]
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
        let close = app.buttons["playback-close"]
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
        let close = app.buttons["playback-close"]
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
        let close = app.buttons["playback-close"]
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
        tap(app.buttons["playback-close"], in: app)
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
        XCTAssertTrue(app.buttons["playback-close"].waitForExistence(timeout: 12))

        let result = try await chapterReport(from: url)
        let playing = try XCTUnwrap(result.startReports.first)
        XCTAssertEqual(playing.source, "33333333333333333333333333333333")
        XCTAssertEqual(result.edlSources, ["33333333333333333333333333333333"])
        let position = try XCTUnwrap(playing.position)
        XCTAssertTrue((239_000_000..<260_000_000).contains(position),
                      "Expected playback to start at the edited boundary at 24 seconds, received \(position) ticks.")
        tap(app.buttons["playback-close"], in: app)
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
        tap(app.buttons["playback-close"], in: app)
    }

    @MainActor
    private func openFixtureTitle(style: String? = nil, resumeRewind: String? = nil, castFixture: URL? = nil) throws -> XCUIApplication {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_NATIVE_TRACK_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local multitrack fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        if let castFixture {
            app.launchEnvironment["MOONFIN_CHROMECAST_FIXTURE_URL"] = castFixture.absoluteString
            app.launchArguments += ["-alwaysAuthenticateSavedProfiles", "NO", "-applyEDL", "NO"]
        }
        if resumeRewind != nil {
            app.launchArguments += ["-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        }
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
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
        search.typeText("Native Track Fixture")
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
}
#endif
