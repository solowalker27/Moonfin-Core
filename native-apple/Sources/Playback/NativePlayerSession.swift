import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class NativePlayerSession {
    typealias EditLoader = (PlaybackRequest, PlaybackServer.Stream) async throws -> EdlPlaybackPolicy?

    enum Prompt: Equatable {
        case edit(String)
        case playback(String, canTranscode: Bool)

        var message: String {
            switch self {
            case .edit(let message), .playback(let message, _): message
            }
        }

        var title: String {
            switch self {
            case .edit: "Playback Edits Unavailable"
            case .playback: "Playback Unavailable"
            }
        }
    }

    let player = AVPlayer()
    private(set) var isLoading = true
    private(set) var isFinished = false
    private(set) var prompt: Prompt?
    private(set) var marker: PlaybackServer.Segment?

    let request: PlaybackRequest
    private let editLoader: EditLoader
    private let onPosition: ((Int64) -> Void)?

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var server: PlaybackServer?
    @ObservationIgnored private var stream: PlaybackServer.Stream?
    @ObservationIgnored private var timeline = PlaybackTimeline(policy: nil)
    @ObservationIgnored private var periodicObserver: Any?
    @ObservationIgnored private var boundaryObserver: Any?
    @ObservationIgnored private var notificationObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var transportObservation: NSKeyValueObservation?
    @ObservationIgnored private var editsOriginalMute: Bool?
    @ObservationIgnored private var resumeAfterEdit = true
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var startedReporting = false
    @ObservationIgnored private var lastProgressReport: Date?
    @ObservationIgnored private var lastReportedPause: Bool?
    @ObservationIgnored private var lastPositionReport: Date?
    @ObservationIgnored private var canReportPosition = false
    @ObservationIgnored private var reportTask: Task<Void, Never>?
    @ObservationIgnored private var markerTask: Task<Void, Never>?
    @ObservationIgnored private var segments: [PlaybackServer.Segment] = []
    @ObservationIgnored private var forceTranscoding = false
    @ObservationIgnored private var fallbackPosition: Double?
    @ObservationIgnored private var activatedAudio = false

    init(
        request: PlaybackRequest,
        onPosition: ((Int64) -> Void)? = nil,
        editLoader: @escaping EditLoader = NativePlayerSession.fetchEdits
    ) {
        self.request = request
        self.onPosition = onPosition
        self.editLoader = editLoader
    }

    func start(transcode: Bool = false) async {
        let initialTime = fallbackPosition ?? Double(max(0, request.resumeTicks)) / 10_000_000
        stop()
        let attempt = generation
        forceTranscoding = transcode
        isLoading = true
        isFinished = false
        prompt = nil

        do {
            let resolved: PlaybackServer.Stream
            let resolvingServer: PlaybackServer?
            if let local = request.localURL {
                resolvingServer = nil
                let duration = request.runtimeTicks.map { Double($0) / 10_000_000 }
                resolved = PlaybackServer.Stream(
                    url: local, sourceID: nil, sessionID: nil, liveStreamID: nil, runtime: duration, method: "DirectPlay"
                )
            } else if let baseURL = request.serverURL {
                let client = PlaybackServer(request: request, baseURL: baseURL)
                resolvingServer = client
                server = client
                resolved = try await client.resolve(forceTranscoding: transcode)
            } else {
                throw PlaybackFailure("The video does not have a playable source.")
            }

            guard generation == attempt, !Task.isCancelled else {
                if let resolvingServer { release(stream: resolved, from: resolvingServer) }
                return
            }
            stream = resolved
            let policy: EdlPlaybackPolicy?
            do {
                policy = try await editLoader(request, resolved)
            } catch {
                guard generation == attempt, !Task.isCancelled else { return }
                isLoading = false
                prompt = .edit(error.localizedDescription)
                return
            }

            guard generation == attempt, !Task.isCancelled else { return }
            await install(stream: resolved, policy: policy, initialTime: initialTime, attempt: attempt)
        } catch {
            guard generation == attempt, !Task.isCancelled else { return }
            isLoading = false
            prompt = .playback(error.localizedDescription, canTranscode: canTranscode)
        }
    }

    func playWithoutEdits() async {
        guard case .edit = prompt else { return }
        prompt = nil
        if player.currentItem != nil {
            timeline = PlaybackTimeline(policy: nil, duration: timeline.duration)
            removeBoundaryObserver()
            setEditMute(false)
            if resumeAfterEdit { player.play() }
            if !startedReporting && !canReportPosition {
                playbackStarted(at: currentTime)
                loadMarkers(attempt: generation)
            }
        } else if let stream {
            let initialTime = fallbackPosition ?? Double(max(0, request.resumeTicks)) / 10_000_000
            await install(stream: stream, policy: nil, initialTime: initialTime, attempt: generation)
        }
    }

    func skipMarker() async {
        guard let marker, !seeking else { return }
        await seek(to: timeline.resolve(mediaTime: marker.range.upperBound))
    }

    func replay() async {
        fallbackPosition = 0
        await start(transcode: forceTranscoding)
    }

    func stop() {
        generation += 1
        markerTask?.cancel()
        markerTask = nil
        seeking = false
        player.pause()
        if canReportPosition { reportPosition(currentTime) }
        canReportPosition = false
        lastPositionReport = nil
        if startedReporting {
            reportProgress(.stop)
        } else if let server, let stream {
            release(stream: stream, from: server)
        }
        startedReporting = false

        if let periodicObserver {
            player.removeTimeObserver(periodicObserver)
            self.periodicObserver = nil
        }
        removeBoundaryObserver()
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        notificationObservers.removeAll()
        statusObservation = nil
        transportObservation = nil
        setEditMute(false)
        player.replaceCurrentItem(with: nil)
        deactivateAudio()
        stream = nil
        server = nil
        marker = nil
        segments.removeAll()
        lastProgressReport = nil
        lastReportedPause = nil
    }

    private var canTranscode: Bool {
        !forceTranscoding && request.serverURL != nil && request.localURL == nil && stream?.method != "Transcode"
    }

    private nonisolated static func fetchEdits(
        request: PlaybackRequest,
        stream: PlaybackServer.Stream
    ) async throws -> EdlPlaybackPolicy? {
        guard request.usesJellyfinEDL, !request.isLive, !request.isAudio,
              request.localURL == nil, let serverURL = request.serverURL else { return nil }
        return try await JellyfinEdlService(serverURL: serverURL, authorization: request.authorization)
            .load(itemID: request.itemID, mediaSourceID: stream.sourceID)
    }

    private func install(stream: PlaybackServer.Stream, policy: EdlPlaybackPolicy?, initialTime: Double, attempt: Int) async {
        isLoading = true
        timeline = PlaybackTimeline(policy: policy, duration: stream.runtime)
        let position = timeline.resolve(mediaTime: request.isLive ? 0 : initialTime)
        if position.isFinished {
            beginReporting(at: position.mediaTime)
            finish(at: position.mediaTime)
            return
        }
        let item = AVPlayerItem(url: stream.url)
        activateAudio()
        player.replaceCurrentItem(with: item)
        observe(item: item)

        if position.playerTime > 0 {
            await seek(to: position, autoplay: true)
            guard attempt == generation, !Task.isCancelled else { return }
        } else {
            setEditMute(position.isMuted)
            player.play()
        }

        guard prompt == nil else { return }
        isLoading = false
        playbackStarted(at: currentTime)
        loadMarkers(attempt: attempt)
    }

    private var currentTime: Double {
        let time = player.currentTime().seconds
        return time.isFinite ? max(0, time) : 0
    }

    private func observe(item: AVPlayerItem) {
        periodicObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.timeChanged() }
        }
        if let policy = timeline.policy {
            let boundaries = Set(policy.boundaries.filter { $0 > 0 })
                .sorted().map { NSValue(time: Self.cmTime($0)) }
            if !boundaries.isEmpty {
                boundaryObserver = player.addBoundaryTimeObserver(forTimes: boundaries, queue: .main) { [weak self] in
                    MainActor.assumeIsolated { self?.timeChanged() }
                }
            }
        }
        let center = NotificationCenter.default
        notificationObservers = [
            center.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.timeChanged(afterSeek: true) }
            },
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isFinished else { return }
                    self.finish(at: self.timeline.duration ?? self.currentTime)
                }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.playbackFailed() }
            }
        ]
        let attempt = generation
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                guard let self, self.generation == attempt else { return }
                self.playbackFailed()
            }
        }
        transportObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.generation == attempt else { return }
                self.timeChanged()
            }
        }
    }

    private func timeChanged(afterSeek: Bool = false) {
        guard !seeking, !isFinished, prompt == nil else { return }

        let current = currentTime
        let position = timeline.resolve(playerTime: current)
        if position.isFinished {
            finish(at: position.mediaTime)
            return
        }
        if position.playerTime > current {
            // Claim the seek before scheduling it so adjacent callbacks cannot both seek.
            seeking = true
            let attempt = generation
            Task {
                guard self.generation == attempt else { return }
                await seek(to: position)
            }
            return
        }

        setEditMute(position.isMuted)
        let activeMarker = segments.first { $0.range.contains(position.mediaTime) }
        if marker != activeMarker { marker = activeMarker }
        if canReportPosition, afterSeek || (lastPositionReport.map { Date().timeIntervalSince($0) >= 10 } ?? true) {
            reportPosition(position.mediaTime)
        }
        if startedReporting, afterSeek || (lastProgressReport.map { Date().timeIntervalSince($0) >= 10 } ?? true) {
            reportProgress()
        } else if startedReporting, lastReportedPause != isPaused {
            reportProgress()
        }
    }

    private func seek(to position: PlaybackTimeline.Position, autoplay: Bool? = nil) async {
        if position.isFinished {
            finish(at: position.mediaTime)
            return
        }
        let attempt = generation
        let shouldResume = autoplay ?? (player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
        let resumeRate = player.rate > 0 ? player.rate : player.defaultRate
        let target = Self.cmTime(position.playerTime)
        player.pause()
        if timeline.policy?.hasActions == true { setEditMute(true) }
        seeking = true
        for _ in 0..<2 {
            let landed = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            guard generation == attempt, !Task.isCancelled else { return }
            if landed, timeline.policy?.skipTarget(at: currentTime) == nil {
                seeking = false
                setEditMute(timeline.resolve(playerTime: currentTime).isMuted)
                if shouldResume { player.playImmediately(atRate: resumeRate) }
                if canReportPosition { reportPosition(currentTime) }
                if startedReporting { reportProgress() }
                return
            }
        }
        seeking = false
        isLoading = false
        if timeline.policy?.hasActions == true {
            resumeAfterEdit = shouldResume
            prompt = .edit("The player could not seek around an edit in this video.")
        } else {
            playbackFailed()
        }
    }

    private func setEditMute(_ muted: Bool) {
        if muted {
            if editsOriginalMute == nil { editsOriginalMute = player.isMuted }
            player.isMuted = true
        } else if let original = editsOriginalMute {
            player.isMuted = original
            editsOriginalMute = nil
        }
    }

    private func activateAudio() {
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.playback, mode: request.isAudio ? .default : .moviePlayback)
            try audioSession.setActive(true)
            activatedAudio = true
        } catch {
            // AVPlayer can still provide video if the audio route has become unavailable.
        }
    }

    private func deactivateAudio() {
        guard activatedAudio else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        activatedAudio = false
    }

    private func loadMarkers(attempt: Int) {
        guard request.supportsMediaSegments, !request.isLive, !request.isAudio, let server else { return }
        markerTask = Task {
            guard let loaded = try? await server.loadSegments(), generation == attempt, !Task.isCancelled else { return }
            segments = loaded
            timeChanged()
        }
    }

    private func removeBoundaryObserver() {
        guard let boundaryObserver else { return }
        player.removeTimeObserver(boundaryObserver)
        self.boundaryObserver = nil
    }

    private func playbackFailed() {
        guard !isFinished else { return }
        if prompt != nil { return }
        fallbackPosition = currentTime > 0 ? currentTime : fallbackPosition
        isLoading = false
        player.pause()
        prompt = .playback("The native player could not play this stream.", canTranscode: canTranscode)
    }

    private func finish(at time: Double) {
        player.pause()
        if startedReporting {
            reportProgress(.stop, at: time)
        } else if let server, let stream {
            release(stream: stream, from: server)
        }
        startedReporting = false
        stream = nil
        reportPosition(time)
        canReportPosition = false
        setEditMute(false)
        deactivateAudio()
        isLoading = false
        isFinished = true
        marker = nil
    }

    private func beginReporting(at time: Double) {
        let shouldReport = server != nil && stream != nil
        startedReporting = shouldReport
        if shouldReport { reportProgress(.start, at: time) }
    }

    private func playbackStarted(at time: Double) {
        canReportPosition = onPosition != nil
        if canReportPosition { reportPosition(time) }
        beginReporting(at: time)
    }

    private func reportPosition(_ seconds: Double) {
        guard let onPosition, let ticks = Int64(exactly: (seconds * 10_000_000).rounded()) else { return }
        lastPositionReport = Date()
        onPosition(max(0, ticks))
    }

    private var isPaused: Bool { player.timeControlStatus == .paused }

    private func release(stream: PlaybackServer.Stream, from server: PlaybackServer) {
        let previous = reportTask
        reportTask = Task {
            await previous?.value
            await server.release(stream)
        }
    }

    private func reportProgress(_ event: PlaybackServer.PlaybackEvent = .progress, at time: Double? = nil) {
        guard let server, let stream else { return }
        let position = time ?? currentTime
        let paused = isPaused
        let muted = player.isMuted
        let previous = reportTask
        lastProgressReport = Date()
        lastReportedPause = paused
        reportTask = Task {
            await previous?.value
            await server.report(event, stream: stream, seconds: position, paused: paused, muted: muted)
        }
    }

    private static func cmTime(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 1_000_000)
    }
}
