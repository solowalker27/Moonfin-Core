import AVFoundation
import XCTest
@testable import MoonfinNative

final class AudiobookTransportTests: XCTestCase {
    func testMusicPlaybackTimeUsesHoursOnlyWhenNeededAndClampsNegativeDurations() {
        XCTAssertEqual(MusicPlaybackTimeDisplay.duration(245), "4:05")
        XCTAssertEqual(MusicPlaybackTimeDisplay.duration(7_113), "1:58:33")
        XCTAssertEqual(MusicPlaybackTimeDisplay.duration(7_207), "2:00:07")
        XCTAssertEqual(MusicPlaybackTimeDisplay.duration(245.999), "4:05")
        XCTAssertEqual(MusicPlaybackTimeDisplay.duration(-30), "0:00")
        XCTAssertEqual(MusicPlaybackTimeDisplay.duration(.nan), "0:00")
    }

    func testMusicTrailingModesUseTheSelectedFormatAndFallBackIfDurationIsUnknown() {
        let now = Date(timeIntervalSince1970: 21 * 3_600 + 10 * 60)
        let timeZone = TimeZone(secondsFromGMT: 0)!
        let uk = Locale(identifier: "en_GB")
        let us = Locale(identifier: "en_US")
        let position = 2_530.0
        let duration = 7_113.0
        XCTAssertEqual(MusicPlaybackTimeDisplay.totalDuration.trailing(position: position, duration: duration,
                        rate: 1, now: now, locale: uk, timeZone: timeZone), .duration("1:58:33"))
        XCTAssertEqual(MusicPlaybackTimeDisplay.timeRemaining.trailing(position: position, duration: duration,
                        rate: 2, now: now, locale: uk, timeZone: timeZone), .remaining("1:16:23"))
        XCTAssertEqual(MusicPlaybackTimeDisplay.timeRemaining.trailing(position: duration + 5, duration: duration,
                        rate: 1, now: now, locale: uk, timeZone: timeZone), .remaining("0:00"))
        XCTAssertEqual(MusicPlaybackTimeDisplay.endsAt.trailing(position: position, duration: duration,
                        rate: 2, now: now, locale: uk, timeZone: timeZone), .endsAt("21:48"))
        let usResult = MusicPlaybackTimeDisplay.endsAt.trailing(position: position, duration: duration,
                        rate: 2, now: now, locale: us, timeZone: timeZone)
        guard case .endsAt(let clock) = usResult else { return XCTFail("Expected a 12-hour clock") }
        XCTAssertEqual(clock.split(whereSeparator: \.isWhitespace).joined(separator: " "), "9:48 PM")
        for invalidRate in [0, -1, .nan, .infinity] {
            XCTAssertEqual(MusicPlaybackTimeDisplay.endsAt.trailing(position: position, duration: duration,
                            rate: invalidRate, now: now, locale: uk, timeZone: timeZone), .endsAt("22:26"))
        }
        for mode in MusicPlaybackTimeDisplay.allCases {
            XCTAssertEqual(mode.trailing(position: 0, duration: nil, rate: 1, now: now, locale: uk, timeZone: timeZone),
                           .duration("0:00"))
        }
        XCTAssertEqual(MusicPlaybackTimeDisplay.endsAt.trailing(position: duration, duration: duration,
                        rate: 1, now: now, locale: uk, timeZone: timeZone), .duration("1:58:33"))
    }

    func testMusicTimePreferenceIsScopedToTheRequestProfileAndUnknownModesUseTheDefault() throws {
        let oldData = Data(#"{"old":"unknown","profile B":"endsAt"}"#.utf8)
        var preferences = MusicPlaybackTimePreferences(data: oldData)
        XCTAssertEqual(preferences.mode(for: "old"), .totalDuration)
        XCTAssertEqual(preferences.mode(for: nil), .totalDuration)
        XCTAssertEqual(preferences.mode(for: "profile A"), .totalDuration)
        preferences.set(.timeRemaining, for: "profile A")
        let saved = MusicPlaybackTimePreferences(data: preferences.data)
        XCTAssertEqual(saved.mode(for: "profile A"), .timeRemaining)
        XCTAssertEqual(saved.mode(for: "profile B"), .endsAt)
        XCTAssertEqual(saved.mode(for: "old"), .totalDuration)
    }

    func testDurationCountsPlaybackTimeInsteadOfPausedOrBufferedWallTime() {
        let start = ContinuousClock().now
        var timer = AudiobookSleepTimer()
        timer.begin(.duration(.seconds(10)), chapters: [], position: 0, runtime: 30, now: start, playing: true)
        XCTAssertFalse(timer.update(now: start.advanced(by: .seconds(3)), position: 6, playing: false))
        XCTAssertEqual(timer.remainingSeconds, 7)
        XCTAssertFalse(timer.update(now: start.advanced(by: .seconds(30)), position: 6, playing: true))
        XCTAssertEqual(timer.remainingSeconds, 7)
        XCTAssertFalse(timer.update(now: start.advanced(by: .seconds(36)), position: 18, playing: true))
        XCTAssertEqual(timer.remainingSeconds, 1)
        XCTAssertTrue(timer.update(now: start.advanced(by: .seconds(37)), position: 20, playing: true))
        XCTAssertNil(timer.setting)
        XCTAssertFalse(timer.update(now: start.advanced(by: .seconds(38)), position: 20, playing: false))
    }

    func testManualSuspensionAndExtensionKeepTheSelectedTimer() {
        let start = ContinuousClock().now
        var timer = AudiobookSleepTimer()
        timer.begin(.duration(.seconds(60)), chapters: [], position: 0, runtime: nil, now: start, playing: true)
        timer.setSuspended(true, now: start.advanced(by: .seconds(10)), position: 10, playing: true)
        XCTAssertTrue(timer.isSuspended)
        XCTAssertEqual(timer.remainingSeconds, 50)
        timer.extendDuration(by: .seconds(300))
        XCTAssertEqual(timer.remainingSeconds, 350)
        XCTAssertFalse(timer.update(now: start.advanced(by: .seconds(900)), position: 70, playing: true))
        XCTAssertEqual(timer.remainingSeconds, 350)
        timer.setSuspended(false, now: start.advanced(by: .seconds(900)), position: 70, playing: true)
        XCTAssertFalse(timer.update(now: start.advanced(by: .seconds(1_249)), position: 170, playing: true))
        XCTAssertEqual(timer.remainingSeconds, 1)
        timer.cancel()
        XCTAssertNil(timer.setting)
        XCTAssertFalse(timer.isSuspended)
    }

    func testEndOfChapterUsesFlutterGraceAndTheActualMediaPosition() {
        let start = ContinuousClock().now
        let chapters = [PlaybackChapter(title: "Opening", start: 0),
                        PlaybackChapter(title: "Middle", start: 12),
                        PlaybackChapter(title: "Ending", start: 26)]
        var timer = AudiobookSleepTimer()
        timer.begin(.endOfChapter, chapters: chapters, position: 11, runtime: 45, now: start, playing: true)
        XCTAssertEqual(timer.remainingSeconds, 15)
        XCTAssertFalse(timer.update(now: start.advanced(by: .seconds(90)), position: 25.9, playing: true))
        XCTAssertEqual(timer.remainingSeconds, 1)
        XCTAssertFalse(timer.update(now: start.advanced(by: .seconds(91)), position: 26, playing: false))
        XCTAssertTrue(timer.update(now: start.advanced(by: .seconds(92)), position: 26, playing: true))

        timer.begin(.endOfChapter, chapters: chapters, position: 34, runtime: 45, now: start, playing: true)
        XCTAssertEqual(timer.remainingSeconds, 11)
        XCTAssertTrue(timer.update(now: start, position: 45, playing: false, reachedEnd: true))

        timer.begin(.endOfChapter, chapters: [], position: 10, runtime: nil, now: start, playing: true)
        XCTAssertNil(timer.setting)
    }

    func testSpeedNormalizationMatchesTheSupportedRangeAndCustomAdjustment() {
        XCTAssertEqual(AudiobookPlaybackSpeed.presets, [0.5, 0.65, 0.8, 1, 1.25, 1.5, 1.75, 2])
        XCTAssertEqual(AudiobookPlaybackSpeed.normalized(1.277), 1.3)
        XCTAssertNil(AudiobookPlaybackSpeed.normalized(.infinity))
        XCTAssertNil(AudiobookPlaybackSpeed.normalized(3.01))
        XCTAssertEqual(AudiobookPlaybackSpeed.step(from: 0.25, by: -1), 0.25)
        XCTAssertEqual(AudiobookPlaybackSpeed.step(from: 2.95, by: 1), 3)
    }

    @MainActor
    func testNativeSpeedPreservesPausedStateAndTimerPausesAtTheLocalChapterBoundary() async throws {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let request = PlaybackRequest(title: "Book", itemID: "fixture", serverURL: nil, userID: "viewer", authorization: "",
            accessToken: "", usesJellyfinEDL: false, runtimeTicks: 180_000_000, localURL: media, isAudio: true,
            offlineChapters: [PlaybackChapter(title: "Start", start: 0), PlaybackChapter(title: "Second", start: 2)],
            isAudiobook: true)
        let session = NativePlayerSession(request: request, startsPaused: true)
        session.setAudiobookSpeed(2)
        await session.start()
        defer { session.stop() }
        XCTAssertEqual(session.player.defaultRate, 2)
        XCTAssertEqual(session.player.timeControlStatus, .paused)
        session.beginAudiobookSleep(.endOfChapter)
        XCTAssertEqual(session.audiobookSleepStatus?.remainingSeconds, 2)
        session.player.play()
        for _ in 0..<100 where session.expiredAudiobookSleep == nil { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertEqual(session.expiredAudiobookSleep, .endOfChapter)
        XCTAssertEqual(session.player.timeControlStatus, .paused)
        XCTAssertEqual(session.navigationPosition, 2, accuracy: 0.65)
        session.resolveExpiredAudiobookSleep(resume: true, restart: false)
        XCTAssertNil(session.expiredAudiobookSleep)
        XCTAssertNotEqual(session.player.timeControlStatus, .paused)
        XCTAssertEqual(session.player.defaultRate, 2)
    }

    @MainActor
    func testElapsedExpiryCanResumeUntimedRestartItsDurationOrRemainPaused() async throws {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let request = PlaybackRequest(title: "Book", itemID: "fixture", serverURL: nil, userID: "viewer", authorization: "",
            accessToken: "", usesJellyfinEDL: false, runtimeTicks: 180_000_000, localURL: media, isAudio: true,
            isAudiobook: true)
        let session = NativePlayerSession(request: request, startsPaused: true)
        await session.start()
        defer { session.stop() }
        let originalItem = try XCTUnwrap(session.player.currentItem)
        let selected: AudiobookSleepTimer.Setting = .duration(.seconds(1))
        func waitForExpiry() async throws {
            for _ in 0..<125 where session.expiredAudiobookSleep == nil { try await Task.sleep(for: .milliseconds(40)) }
            XCTAssertEqual(session.expiredAudiobookSleep, selected)
            XCTAssertEqual(session.player.timeControlStatus, .paused)
            XCTAssertTrue(session.player.currentItem === originalItem)
        }

        session.beginAudiobookSleep(selected)
        session.player.play()
        try await waitForExpiry()
        session.resolveExpiredAudiobookSleep(resume: true, restart: false)
        XCTAssertNil(session.audiobookSleepStatus)
        XCTAssertNil(session.expiredAudiobookSleep)
        XCTAssertNotEqual(session.player.timeControlStatus, .paused)

        session.beginAudiobookSleep(selected)
        try await waitForExpiry()
        let originalPause = session.navigationPosition
        session.resolveExpiredAudiobookSleep(resume: true, restart: true)
        XCTAssertEqual(session.audiobookSleepStatus?.setting, selected)
        try await waitForExpiry()
        XCTAssertGreaterThan(session.navigationPosition, originalPause + 0.5)
        let finalPause = session.navigationPosition
        session.resolveExpiredAudiobookSleep(resume: false, restart: false)
        XCTAssertNil(session.audiobookSleepStatus)
        XCTAssertNil(session.expiredAudiobookSleep)
        XCTAssertEqual(session.player.timeControlStatus, .paused)
        XCTAssertEqual(session.navigationPosition, finalPause)
    }
}
