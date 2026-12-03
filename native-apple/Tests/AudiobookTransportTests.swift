import AVFoundation
import XCTest
@testable import MoonfinNative

final class AudiobookTransportTests: XCTestCase {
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
}
