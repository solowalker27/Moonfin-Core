#if os(iOS)
import AVFAudio
import CoreMedia
import Observation
import Speech

enum VoiceSearchFailure: Error, Equatable {
    case microphoneDenied, unavailable, interrupted, noSpeech, noMatch
}

enum VoiceSearchUpdate {
    case listening
    case transcript(String)
}

@MainActor
protocol VoiceSearchInput: AnyObject {
    func recognize(locale: Locale, report: @escaping @MainActor (VoiceSearchUpdate) -> Void) async throws -> String?
    func finish()
}

@MainActor
@Observable
final class NativeVoiceSearch {
    enum Phase: Equatable {
        case idle, preparing, listening, finishing, failed(VoiceSearchFailure)

        var isRunning: Bool {
            switch self {
            case .preparing, .listening, .finishing: true
            case .idle, .failed: false
            }
        }
    }

    private(set) var phase = Phase.idle
    @ObservationIgnored private let makeInput: () -> any VoiceSearchInput
    @ObservationIgnored private let listeningLimit: Duration
    @ObservationIgnored private let pauseLimit: Duration
    @ObservationIgnored private var run: (id: UUID, input: any VoiceSearchInput)?
    @ObservationIgnored private var recording: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var transcript = ""

    init(makeInput: @escaping () -> any VoiceSearchInput,
         listeningLimit: Duration = .seconds(30), pauseLimit: Duration = .seconds(3)) {
        self.makeInput = makeInput
        self.listeningLimit = listeningLimit
        self.pauseLimit = pauseLimit
    }

    static func make() -> NativeVoiceSearch {
        NativeVoiceSearch {
            #if DEBUG
            if let fixture = VoiceSearchFixture.fromLaunchArguments { return fixture }
            #endif
            return OnDeviceVoiceSearchInput()
        }
    }

    static func recognitionLocale(_ app: Locale, _ device: Locale) -> Locale {
        guard app.region == nil, let language = app.language.languageCode,
              language == device.language.languageCode, device.region != nil else { return app }
        var components = Locale.Components(identifier: app.identifier)
        components.region = device.region
        return Locale(components: components)
    }

    func start(locale: Locale, preview: @escaping (String) -> Void, submit: @escaping (String) -> Void) {
        guard run == nil else { return }
        let id = UUID()
        let input = makeInput()
        run = (id, input)
        phase = .preparing
        recording = Task { [weak self] in
            do {
                let final = try await input.recognize(locale: locale) { [weak self] update in
                    self?.receive(update, for: id, preview: preview)
                }
                guard let self, self.run?.id == id, !Task.isCancelled else { return }
                guard let term = final?.trimmingCharacters(in: .whitespacesAndNewlines), !term.isEmpty else {
                    self.end(.failed(self.transcript.isEmpty ? .noSpeech : .noMatch))
                    return
                }
                self.end(.idle)
                submit(term)
            } catch {
                guard let self, self.run?.id == id, !Task.isCancelled else { return }
                self.end(.failed(error as? VoiceSearchFailure ?? .interrupted))
            }
        }
    }

    func stop() {
        switch phase {
        case .preparing:
            cancel()
        case .listening:
            phase = .finishing
            deadline?.cancel()
            pause?.cancel()
            run?.input.finish()
        case .idle, .finishing, .failed:
            break
        }
    }

    func cancel() {
        let input = run?.input
        recording?.cancel()
        end(.idle)
        input?.finish()
    }

    private func receive(_ update: VoiceSearchUpdate, for id: UUID, preview: (String) -> Void) {
        guard run?.id == id else { return }
        switch update {
        case .listening:
            guard phase == .preparing else { return }
            phase = .listening
            deadline = stopAfter(listeningLimit, id: id)
        case .transcript(let value):
            guard phase == .listening || phase == .finishing else { return }
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text != transcript else { return }
            transcript = text
            if phase == .listening {
                pause?.cancel()
                pause = stopAfter(pauseLimit, id: id)
            }
            preview(text)
        }
    }

    private func stopAfter(_ duration: Duration, id: UUID) -> Task<Void, Never> {
        Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard let self, self.run?.id == id else { return }
            self.stop()
        }
    }

    private func end(_ phase: Phase) {
        run = nil
        recording = nil
        deadline?.cancel()
        pause?.cancel()
        deadline = nil
        pause = nil
        transcript = ""
        self.phase = phase
    }
}

struct VoiceSearchTranscript {
    private(set) var finalText = ""
    private var volatileText = ""
    private var finalizedThrough = CMTime.zero
    private let separator: String

    init(locale: Locale = Locale(identifier: "en")) {
        switch locale.language.languageCode?.identifier {
        case "zh", "ja", "th", "lo", "km", "my": separator = ""
        default: separator = " "
        }
    }

    mutating func update(_ text: String, range: CMTimeRange, isFinal: Bool) -> String {
        if CMTimeCompare(range.start, finalizedThrough) >= 0 {
            volatileText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if isFinal {
                finalText = combined
                volatileText = ""
                finalizedThrough = range.end
            }
        }
        return combined
    }

    private var combined: String {
        [finalText, volatileText].filter { !$0.isEmpty }.joined(separator: separator)
    }
}

private final class OnDeviceVoiceSearchInput: VoiceSearchInput {
    private var microphone: VoiceSearchMicrophone?

    func recognize(locale: Locale, report: @escaping @MainActor (VoiceSearchUpdate) -> Void) async throws -> String? {
        guard await AVAudioApplication.requestRecordPermission() else { throw VoiceSearchFailure.microphoneDenied }
        try Task.checkCancellation()
        guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
            throw VoiceSearchFailure.unavailable
        }
        let transcriber = DictationTranscriber(locale: supported, contentHints: [.shortForm],
            transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        let format: AVAudioFormat
        do {
            if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await installation.downloadAndInstall()
            }
            guard let supportedFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                throw VoiceSearchFailure.unavailable
            }
            format = supportedFormat
        } catch {
            try Task.checkCancellation()
            throw VoiceSearchFailure.unavailable
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()

        let microphone = try VoiceSearchMicrophone(format: format)
        self.microphone = microphone
        defer { finish() }
        report(.listening)

        return try await withTaskCancellationHandler {
            async let final = Self.readTranscript(transcriber, locale: supported, report: report)
            do {
                try await analyzer.start(inputSequence: microphone.inputs)
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                return try await final
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    func finish() {
        microphone?.stop()
        microphone = nil
    }

    private static func readTranscript(_ transcriber: DictationTranscriber, locale: Locale,
                                       report: @MainActor (VoiceSearchUpdate) -> Void) async throws -> String? {
        var transcript = VoiceSearchTranscript(locale: locale)
        for try await result in transcriber.results {
            let text = transcript.update(String(result.text.characters), range: result.range, isFinal: result.isFinal)
            report(.transcript(text))
        }
        return transcript.finalText
    }
}

@MainActor
private final class VoiceSearchMicrophone {
    let inputs: AsyncThrowingStream<AnalyzerInput, Error>
    private let continuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation
    private let engine = AVAudioEngine()
    private let session = AVAudioSession.sharedInstance()
    private let configuration: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)
    private var installedTap = false

    init(format: AVAudioFormat) throws {
        (inputs, continuation) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingNewest(24))
        configuration = (session.category, session.mode, session.categoryOptions)
        do {
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)
            let node = engine.inputNode
            let nativeFormat = node.outputFormat(forBus: 0)
            guard nativeFormat.sampleRate > 0, nativeFormat.channelCount > 0,
                  let converter = AVAudioConverter(from: nativeFormat, to: format) else {
                throw VoiceSearchFailure.unavailable
            }
            node.installTap(onBus: 0, bufferSize: 4096, format: nativeFormat,
                            block: Self.capture(converter, format: format, continuation: continuation))
            installedTap = true
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if installedTap {
            engine.inputNode.removeTap(onBus: 0)
            installedTap = false
        }
        engine.stop()
        continuation.finish()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(configuration.0, mode: configuration.1, options: configuration.2)
    }

    private nonisolated static func capture(_ converter: AVAudioConverter, format: AVAudioFormat,
                                            continuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation)
        -> AVAudioNodeTapBlock {
        { buffer, _ in
            let frames = ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate)
            let capacity = AVAudioFrameCount(frames) + 16
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
                continuation.finish(throwing: VoiceSearchFailure.unavailable)
                return
            }
            var didReadBuffer = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                inputStatus.pointee = didReadBuffer ? .noDataNow : .haveData
                defer { didReadBuffer = true }
                return didReadBuffer ? nil : buffer
            }
            if status == .error {
                continuation.finish(throwing: error ?? VoiceSearchFailure.interrupted as Error)
            } else if output.frameLength > 0 {
                continuation.yield(AnalyzerInput(buffer: output))
            }
        }
    }
}

#if DEBUG
private final class VoiceSearchFixture: VoiceSearchInput {
    private let scenario: String
    private var stopRequested = false

    static var fromLaunchArguments: VoiceSearchFixture? {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--demo"), let index = arguments.firstIndex(of: "--voice-search-fixture"),
              arguments.indices.contains(index + 1) else { return nil }
        let scenario = arguments[index + 1]
        guard ["transcript", "departure", "denied", "unavailable", "empty"].contains(scenario) else { return nil }
        return VoiceSearchFixture(scenario: scenario)
    }

    init(scenario: String) { self.scenario = scenario }

    func recognize(locale: Locale, report: @escaping @MainActor (VoiceSearchUpdate) -> Void) async throws -> String? {
        switch scenario {
        case "denied": throw VoiceSearchFailure.microphoneDenied
        case "unavailable": throw VoiceSearchFailure.unavailable
        case "empty":
            report(.listening)
            return nil
        case "departure":
            report(.listening)
            try? await Task.sleep(for: .seconds(5))
            report(.transcript("Stale Voice Transcript"))
            return "Stale Voice Transcript"
        default:
            report(.listening)
            report(.transcript("Silent"))
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(4)
            while !stopRequested && clock.now < deadline {
                try await Task.sleep(for: .milliseconds(30))
            }
            try Task.checkCancellation()
            report(.transcript(" Silent Coast "))
            return " Silent Coast "
        }
    }

    func finish() { stopRequested = true }
}
#endif
#endif
