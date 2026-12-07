#if os(iOS)
import CoreMedia
import XCTest
@testable import MoonfinNative

@MainActor
final class NativeVoiceSearchTests: XCTestCase {
    // test/data/services/voice_search_controller_test.dart
    func testAReopenedSessionReceivesItsOwnCompletionAndErrors() async {
        let cancelled = ControlledVoiceInput()
        let succeeding = ControlledVoiceInput()
        let rejected = ControlledVoiceInput()
        var inputs = [cancelled, succeeding, rejected]
        var applied: [String] = []
        let voice = NativeVoiceSearch(makeInput: { inputs.removeFirst() })

        voice.start(locale: .current, preview: { _ in }, submit: { applied.append($0) })
        await cancelled.waitUntilStarted()
        cancelled.report(.listening)
        XCTAssertEqual(voice.phase, .listening)
        voice.cancel()
        XCTAssertEqual(voice.phase, .idle)

        voice.start(locale: .current, preview: { _ in }, submit: { applied.append($0) })
        await succeeding.waitUntilStarted()
        cancelled.report(.transcript("Old profile"))
        cancelled.end("Old profile")
        succeeding.report(.listening)
        succeeding.report(.transcript("Current profile"))
        succeeding.end("Current profile")
        await voice.waitForPhase(.idle)
        XCTAssertEqual(applied, ["Current profile"])

        voice.start(locale: .current, preview: { _ in }, submit: { applied.append($0) })
        await rejected.waitUntilStarted()
        rejected.end(throwing: VoiceSearchFailure.microphoneDenied)
        await voice.waitForPhase(.failed(.microphoneDenied))
        XCTAssertEqual(applied, ["Current profile"])
    }

    // SearchScreen._applyVoiceSearchResult previews partials and saves the completed term once.
    func testPartialTranscriptAndGracefulStopSubmitOnlyTheLastTerm() async {
        let input = ControlledVoiceInput()
        let voice = NativeVoiceSearch(makeInput: { input })
        var previews: [String] = []
        var submissions: [String] = []

        voice.start(locale: .current, preview: { previews.append($0) }, submit: { submissions.append($0) })
        await input.waitUntilStarted()
        input.report(.listening)
        input.report(.transcript(" "))
        input.report(.transcript(" Silent "))
        input.report(.transcript(" Silent "))
        XCTAssertEqual(previews, ["Silent"])
        XCTAssertTrue(submissions.isEmpty)

        voice.stop()
        XCTAssertEqual(input.finishCount, 1)
        XCTAssertEqual(voice.phase, .finishing)
        input.report(.transcript("  Silent Coast  "))
        input.end("  Silent Coast  ")
        await voice.waitForPhase(.idle)
        XCTAssertEqual(previews, ["Silent", "Silent Coast"])
        XCTAssertEqual(submissions, ["Silent Coast"])
    }

    func testLeavingWhileWaitingForPermissionDiscardsTheSession() async {
        let input = ControlledVoiceInput()
        let voice = NativeVoiceSearch(makeInput: { input })
        var applied: [String] = []
        voice.start(locale: .current, preview: { applied.append($0) }, submit: { applied.append($0) })
        await input.waitUntilStarted()

        voice.cancel()
        input.report(.listening)
        input.report(.transcript("Late text"))
        input.end("Late text")
        XCTAssertEqual(voice.phase, .idle)
        XCTAssertTrue(applied.isEmpty)
    }

    func testPauseStopsCaptureAndAnEmptySessionDoesNotSubmit() async {
        let spoken = ControlledVoiceInput()
        let empty = ControlledVoiceInput()
        var inputs = [spoken, empty]
        let voice = NativeVoiceSearch(makeInput: { inputs.removeFirst() },
                                      listeningLimit: .milliseconds(120), pauseLimit: .milliseconds(25))
        var applied: [String] = []
        voice.start(locale: .current, preview: { _ in }, submit: { applied.append($0) })
        await spoken.waitUntilStarted()
        spoken.report(.listening)
        spoken.report(.transcript("Coast"))
        await voice.waitForPhase(.finishing)
        XCTAssertEqual(spoken.finishCount, 1)
        spoken.end("Coast")
        await voice.waitForPhase(.idle)

        voice.start(locale: .current, preview: { _ in }, submit: { applied.append($0) })
        await empty.waitUntilStarted()
        empty.report(.listening)
        await voice.waitForPhase(.finishing)
        XCTAssertEqual(empty.finishCount, 1)
        empty.end()
        await voice.waitForPhase(.failed(.noSpeech))
        XCTAssertEqual(applied, ["Coast"])
    }

    func testVolatileOnlyTranscriptDoesNotEnterSearchHistory() async {
        let input = ControlledVoiceInput()
        let voice = NativeVoiceSearch(makeInput: { input })
        var applied: [String] = []
        voice.start(locale: .current, preview: { _ in }, submit: { applied.append($0) })
        await input.waitUntilStarted()
        input.report(.listening)
        input.report(.transcript("Unconfirmed"))
        input.end()
        await voice.waitForPhase(.failed(.noMatch))
        XCTAssertTrue(applied.isEmpty)
    }

    // SearchScreen's _effectiveLocale uses the device region when the language matches.
    func testLanguageOnlyLocaleBorrowsMatchingDeviceRegion() {
        let locale = NativeVoiceSearch.recognitionLocale
        XCTAssertEqual(locale(Locale(identifier: "en"), Locale(identifier: "en-GB")).region?.identifier, "GB")
        XCTAssertNil(locale(Locale(identifier: "fr"), Locale(identifier: "en-GB")).region)
        XCTAssertEqual(locale(Locale(identifier: "fr-CA"), Locale(identifier: "fr-FR")).region?.identifier, "CA")
    }

    func testTranscriptionReplacesVolatileAudioAndKeepsFinalSegments() {
        var transcription = VoiceSearchTranscript()
        XCTAssertEqual(transcription.update("Silent C", range: range(0, 2), isFinal: false), "Silent C")
        XCTAssertEqual(transcription.update("Silent Coast", range: range(0, 3), isFinal: true), "Silent Coast")
        XCTAssertEqual(transcription.update("and", range: range(3, 1), isFinal: true), "Silent Coast and")
        XCTAssertEqual(transcription.update("the", range: range(4, 1), isFinal: false), "Silent Coast and the")
        XCTAssertEqual(transcription.update("The Tide", range: range(4, 2), isFinal: true), "Silent Coast and The Tide")
    }

    private func range(_ start: Int64, _ duration: Int64) -> CMTimeRange {
        CMTimeRange(start: CMTime(value: start, timescale: 1), duration: CMTime(value: duration, timescale: 1))
    }
}

@MainActor
private final class ControlledVoiceInput: VoiceSearchInput {
    private var sink: (@MainActor (VoiceSearchUpdate) -> Void)?
    private var completion: CheckedContinuation<String?, Error>?
    private var started: CheckedContinuation<Void, Never>?
    private(set) var finishCount = 0

    func recognize(locale: Locale, report: @escaping @MainActor (VoiceSearchUpdate) -> Void) async throws -> String? {
        sink = report
        return try await withCheckedThrowingContinuation {
            completion = $0
            started?.resume()
            started = nil
        }
    }

    func waitUntilStarted() async {
        guard completion == nil else { return }
        await withCheckedContinuation { started = $0 }
    }

    func finish() { finishCount += 1 }

    func report(_ update: VoiceSearchUpdate) { sink?(update) }

    func end(_ final: String? = nil, throwing error: Error? = nil) {
        if let error { completion?.resume(throwing: error) }
        else { completion?.resume(returning: final) }
        completion = nil
    }
}

private extension NativeVoiceSearch {
    func waitForPhase(_ expected: Phase, file: StaticString = #filePath, line: UInt = #line) async {
        let clock = ContinuousClock()
        let limit = clock.now + .seconds(2)
        while phase != expected && clock.now < limit {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(phase, expected, file: file, line: line)
    }
}
#endif
