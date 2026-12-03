import AVFoundation
import XCTest
@testable import MoonfinNative

@MainActor
final class LibriVoxPlaybackTests: XCTestCase {
    func testNativePlaybackStartsAtSelectedChapterAndAdvances() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try makeSilence(duration: 1, at: file)
        let chapters = (1...3).map { index in
            LibriVoxChapter(id: String(index), number: index, title: "Chapter \(index)", url: file, duration: 1, readers: [])
        }
        let session = LibriVoxPlayback(chapters: chapters)
        defer { session.stop() }
        session.play(chapterAt: 1)
        XCTAssertEqual(session.currentChapter?.title, "Chapter 2")
        let advanced = await wait { session.currentChapter?.id == "3" }
        XCTAssertTrue(advanced)
        let finished = await wait { session.isFinished }
        XCTAssertTrue(finished)
        XCTAssertEqual(session.currentChapter?.title, "Chapter 3")
    }

    func testNativePlaybackRestoresTheSavedTimeWithinAChapter() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try makeSilence(duration: 4, at: file)
        let chapter = LibriVoxChapter(id: "saved", number: 1, title: "Saved Chapter", url: file, duration: 4, readers: [])
        let session = LibriVoxPlayback(chapters: [chapter])
        defer { session.stop() }
        session.play(chapterAt: 0, from: 2)
        let advanced = await wait { session.elapsed > 2.15 }
        XCTAssertTrue(advanced)
        XCTAssertEqual(session.currentChapter?.id, "saved")
        XCTAssertNil(session.failure)
    }

    func testPublicInternetArchiveChapterReachesReadyAndAdvancesTime() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_LIBRIVOX_AUDIO"] == "1" else {
            throw XCTSkip("Enable the opt-in public Internet Archive playback test.")
        }
        let url = try XCTUnwrap(URL(string: "https://archive.org/download/count_monte_cristo_0711_librivox/count_of_monte_cristo_002_dumas_64kb.mp3"))
        let chapter = LibriVoxChapter(id: "chapter-two", number: 2, title: "Father and Son", url: url, duration: 1157, readers: [])
        let session = LibriVoxPlayback(chapters: [chapter])
        defer { session.stop() }
        session.play(chapterAt: 0)
        let advanced = await wait(seconds: 30) { session.elapsed > 0.6 || session.failure != nil }
        XCTAssertTrue(advanced)
        XCTAssertNil(session.failure)
        XCTAssertGreaterThan(session.elapsed, 0.6)
    }

    private func wait(seconds: Int = 12, until condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(seconds))
        while clock.now < deadline, !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        return condition()
    }

    private func makeSilence(duration: Int, at url: URL) throws {
        let rate = 8_000
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        let samples = rate * duration * 2
        data.append(Data("RIFF".utf8))
        append(UInt32(36 + samples))
        data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(rate))
        append(UInt32(rate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(Data("data".utf8))
        append(UInt32(samples))
        data.append(Data(repeating: 0, count: samples))
        try data.write(to: url)
    }
}
