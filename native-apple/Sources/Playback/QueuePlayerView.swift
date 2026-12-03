import SwiftUI

struct QueuePlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage("stillWatchingBehavior") private var stillWatchingBehavior = StillWatchingBehavior.disabled
    @AppStorage(ScreensaverContext.audioPreferenceKey) private var showsScreensaverDuringAudio = false
    @State private var queue: PlaybackQueue
    @State private var stillWatching = StillWatchingState()
    @State private var showsQueue = false
    @State private var secondsRemaining = 0
    @State private var transportSignal: RemotePlaybackSignal?
    @State private var transportPlayerID: UUID?
    @State private var preparingCinema: Bool
    @State private var lastCinemaSkip: ContinuousClock.Instant?

    let autoplay: Bool
    let allowRepeats: Bool
    let loadUpcoming: @MainActor () async -> [PlaybackRequest]
    let onFinish: (PlaybackRequest) -> Void
    let onPosition: (PlaybackRequest, Int64) -> Void
    let onClose: (() -> Void)?
    let remoteSignal: RemotePlaybackSignal?
    let screensaverCatalog: CatalogModel?
    let liveTVSession: ServerSession?
    let loadCinemaPrerolls: (@MainActor () async -> [PlaybackRequest])?

    private let autoplayDelay = 7

    init(
        request: PlaybackRequest,
        autoplay: Bool,
        allowRepeats: Bool = false,
        loadUpcoming: @escaping @MainActor () async -> [PlaybackRequest] = { [] },
        onFinish: @escaping (PlaybackRequest) -> Void,
        onPosition: @escaping (PlaybackRequest, Int64) -> Void,
        onClose: (() -> Void)? = nil,
        remoteSignal: RemotePlaybackSignal? = nil,
        screensaverCatalog: CatalogModel? = nil,
        liveTVSession: ServerSession? = nil,
        loadCinemaPrerolls: (@MainActor () async -> [PlaybackRequest])? = nil
    ) {
        _queue = State(initialValue: PlaybackQueue(request: request))
        _preparingCinema = State(initialValue: loadCinemaPrerolls != nil)
        self.autoplay = autoplay
        self.allowRepeats = allowRepeats
        self.loadUpcoming = loadUpcoming
        self.onFinish = onFinish
        self.onPosition = onPosition
        self.onClose = onClose
        self.remoteSignal = remoteSignal
        self.screensaverCatalog = screensaverCatalog
        self.liveTVSession = liveTVSession
        self.loadCinemaPrerolls = loadCinemaPrerolls
    }

    var body: some View {
        let context: ScreensaverContext = queue.current.isAudio ? .audio : .video
        if preparingCinema {
            cinemaPreparation
        } else if let screensaverCatalog, context.isEligible(allowDuringAudio: showsScreensaverDuringAudio,
                                                      kidsMode: kidsModePolicy.enabled) {
            ScreensaverHost(catalog: screensaverCatalog, available: true, previewRequest: nil) {
                playerSurface
            }
        } else {
            playerSurface
        }
    }

    private var cinemaPreparation: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ProgressView("Preparing \(queue.current.title)…")
        }
        .overlay(alignment: .topTrailing) {
            Button("Close Player", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .accessibilityIdentifier("playback-close")
                .padding()
        }
        .preferredColorScheme(.dark)
        #if os(tvOS)
        .onExitCommand(perform: close)
        #endif
        .task {
            let prerolls = await loadCinemaPrerolls?() ?? []
            guard !Task.isCancelled else { return }
            queue = PlaybackQueue(request: queue.current, prerolls: prerolls)
            preparingCinema = false
        }
    }

    @ViewBuilder private var playerSurface: some View {
        let request = queue.current
        let playbackID = queue.playbackID
        let countdown = countdownPrompt
        NativePlayerView(request: request, onFinish: {
            if request.cinemaPreroll != nil {
                queue.advanceCinemaPreroll(playbackID: playbackID)
            } else if queue.finish(playbackID: playbackID) {
                stillWatching.recordCompletion(isEpisode: request.isEpisode)
                onFinish(request)
            }
        }, onPosition: { ticks in
            if request.cinemaPreroll == nil { onPosition(request, ticks) }
        }, onReplay: {
            if queue.playbackID == playbackID {
                stillWatching.noteActivity()
                queue.restartCurrent()
            }
        }, onActivity: {
            if queue.playbackID == playbackID { stillWatching.noteActivity() }
        }, onClose: onClose, remoteSignal: transportPlayerID == playbackID ? transportSignal : nil,
           liveTVSession: request.isLive && kidsModePolicy.allows(.liveTV) ? liveTVSession : nil,
           onLiveChannelSelected: { next in
               guard queue.playbackID == playbackID, kidsModePolicy.allows(.liveTV) else { return }
               queue = PlaybackQueue(request: next)
           },
           allowsKeyboardInput: !showsQueue && stillWatching.pending == nil,
           hasNextAudioItem: !queue.upcoming.isEmpty, onQueueStep: { action in
            guard queue.playbackID == playbackID else { return false }
            let changed = action == .next ? queue.playUpcoming(at: 0) : queue.playPrevious()
            if changed { stillWatching.noteActivity() }
            return changed
        }, reserveCinemaSkip: {
            guard queue.playbackID == playbackID, queue.current.cinemaPreroll == .skippable else { return false }
            let now = ContinuousClock.now
            guard CinemaSkipWindow.canSkip(after: lastCinemaSkip, now: now) else { return false }
            lastCinemaSkip = now
            return true
        })
        .id(playbackID)
        .overlay(alignment: .topTrailing) { queueButton }
        .overlay(alignment: .bottomTrailing) {
            if let nextUp = queue.nextUp, let candidate = queue.upcoming.first,
               !advancesWithoutCountdown, stillWatching.pending == nil {
                nextUpCard(nextUp, title: candidate.title)
                    .padding()
            }
        }
        .sheet(isPresented: $showsQueue) { queueSheet }
        .alert("Still Watching?", isPresented: Binding(get: { stillWatching.pending != nil }, set: { _ in })) {
            Button("Continue") { resolveStillWatching(continueWatching: true) }
            Button("Stop", role: .cancel) { resolveStillWatching(continueWatching: false) }
        }
        #if os(tvOS)
        .onExitCommand(perform: close)
        #endif
        .preferredColorScheme(.dark)
        .task {
            let upcoming = await loadUpcoming()
            guard !Task.isCancelled else { return }
            queue.append(upcoming, allowRepeats: allowRepeats)
        }
        .task(id: countdown) {
            guard let countdown else { return }
            if advancesWithoutCountdown {
                queue.advance(countdown)
            } else {
                await runCountdown(for: countdown)
            }
        }
        .onChange(of: remoteSignal) { _, signal in
            guard let signal else { return }
            stillWatching.noteActivity()
            switch signal.command {
            case .next: _ = queue.playUpcoming(at: 0)
            case .previous: _ = queue.playPrevious()
            default:
                transportPlayerID = queue.playbackID
                transportSignal = signal
            }
        }
    }

    private var advancesWithoutCountdown: Bool { autoplay && queue.current.isAudio }

    private var countdownPrompt: PlaybackQueue.NextUp? {
        guard autoplay, !showsQueue, stillWatching.pending == nil,
              advancesWithoutCountdown || scenePhase == .active else { return nil }
        return queue.nextUp
    }

    @ViewBuilder
    private var queueButton: some View {
        if queue.previous != nil || !queue.upcoming.isEmpty {
            Button {
                showsQueue = true
            } label: {
                Label("Playback Queue", systemImage: "list.bullet.rectangle")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .accessibilityValue(queue.current.title)
            .accessibilityIdentifier("playback.queue")
            .padding()
            #if os(tvOS)
            .padding(.trailing, 90)
            #else
            .padding(.trailing, 54)
            #endif
        }
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                Section("Now Playing") {
                    Label(queue.current.title, systemImage: "play.fill")
                    if let previous = queue.previous {
                        Button("Previous: \(previous.title)", systemImage: "backward.end") {
                            if queue.playPrevious() {
                                stillWatching.noteActivity()
                                showsQueue = false
                            }
                        }
                    }
                }
                Section("Up Next") {
                    if queue.upcoming.isEmpty {
                        Text("No upcoming titles").foregroundStyle(.secondary)
                    }
                    ForEach(Array(queue.upcoming.enumerated()), id: \.offset) { offset, entry in
                        Button(entry.title) {
                            if queue.playUpcoming(at: offset) {
                                stillWatching.noteActivity()
                                showsQueue = false
                            }
                        }
                        .accessibilityIdentifier("playback.queue.item.\(entry.itemID)")
                    }
                    #if os(iOS)
                    .onDelete { queue.removeUpcoming(at: $0) }
                    .onMove { queue.moveUpcoming(from: $0, to: $1) }
                    #endif
                }
            }
            .navigationTitle("Playback Queue")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { showsQueue = false }
                }
                #if os(iOS)
                if !queue.upcoming.isEmpty {
                    ToolbarItem(placement: .primaryAction) { EditButton() }
                }
                #endif
            }
        }
    }

    private func nextUpCard(_ prompt: PlaybackQueue.NextUp, title: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Next Up").font(.subheadline).foregroundStyle(.secondary)
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 12)
                Button("Dismiss Next Up", systemImage: "xmark") {
                    queue.dismissNextUp()
                }
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("playback.next-up.dismiss")
            }
            if autoplay {
                let remaining = secondsRemaining > 0 ? secondsRemaining : autoplayDelay
                ProgressView(
                    value: Double(remaining), total: Double(autoplayDelay)
                ) {
                    Text("Playing in \(remaining) seconds")
                        .font(.caption)
                        .monospacedDigit()
                }
            }
            Button("Play Next", systemImage: "play.fill") { advanceEpisode(prompt) }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("playback.next-up.play")
        }
        .padding(20)
        .frame(maxWidth: 310, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
    }

    private func runCountdown(for prompt: PlaybackQueue.NextUp) async {
        do {
            for remaining in stride(from: autoplayDelay, through: 1, by: -1) {
                try Task.checkCancellation()
                secondsRemaining = remaining
                try await Task.sleep(for: .seconds(1))
            }
            try Task.checkCancellation()
            advanceEpisode(prompt)
        } catch {
            return
        }
    }

    private func advanceEpisode(_ prompt: PlaybackQueue.NextUp) {
        guard queue.nextUp == prompt, let next = queue.upcoming.first else { return }
        if !stillWatching.holdAdvance(prompt, behavior: stillWatchingBehavior, nextIsEpisode: next.isEpisode) {
            queue.advance(prompt)
        }
    }

    private func resolveStillWatching(continueWatching: Bool) {
        switch stillWatching.resolve(continueWatching: continueWatching, current: queue.nextUp) {
        case .none: break
        case .advance(let prompt): queue.advance(prompt)
        case .exit: close()
        }
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }
}
