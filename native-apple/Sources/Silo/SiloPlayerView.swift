import AVKit
import SwiftUI

struct SiloPlayerPresentation: Identifiable {
    let title: SiloTitle
    let start: Double
    var id: String { title.id }
}

struct SiloPlayerView: View {
    let client: SiloClient
    let presentation: SiloPlayerPresentation
    let onSessionError: (any Error) -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var player = AVPlayer()
    @State private var playback: SiloPlaybackSession?
    @State private var activePlan: SiloPlaybackPlan?
    @State private var quality = SiloPlaybackQuality.automatic
    @State private var qualityOperation: Task<Void, Never>?
    @State private var qualityError: String?
    @State private var itemObservation: NSKeyValueObservation?
    @State private var pauseObservation: NSKeyValueObservation?
    @State private var timeObserver: Any?
    @State private var errorMessage: String?
    @State private var isPreparing = true
    @State private var hasPlayed = false
    @State private var didClose = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: player)
                .ignoresSafeArea()
                .accessibilityIdentifier("silo.playback")
            if isPreparing || qualityOperation != nil {
                ProgressView("Preparing \(presentation.title.title)…")
                    .tint(.white)
                    .foregroundStyle(.white)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .padding()
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
        }
        .overlay(alignment: .topLeading) {
            if activePlan?.canChangeQuality == true {
                Menu("Video Quality", systemImage: "slider.horizontal.3") {
                    ForEach(SiloPlaybackQuality.allCases) { choice in
                        Button {
                            changeQuality(choice)
                        } label: {
                            if quality == choice { Label(choice.title, systemImage: "checkmark") }
                            else { Text(choice.title) }
                        }
                    }
                }
                .buttonStyle(.glass)
                .labelStyle(.iconOnly)
                .disabled(isPreparing || qualityOperation != nil || errorMessage != nil)
                .padding()
                .accessibilityIdentifier("silo.playback.quality")
            }
        }
        .alert("Couldn’t Change Video Quality", isPresented: Binding(
            get: { qualityError != nil },
            set: { if !$0 { qualityError = nil } }
        )) {
            Button("OK", role: .cancel) { qualityError = nil }
        } message: {
            Text(qualityError ?? "")
        }
        .overlay(alignment: .topTrailing) {
            Button("Close Player", systemImage: "xmark") {
                close()
                dismiss()
            }
            .buttonStyle(.glass)
            .labelStyle(.iconOnly)
            .padding()
            .accessibilityIdentifier("silo.playback.close")
        }
        .task { await open() }
        .onDisappear(perform: close)
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            close()
            dismiss()
        }
    }

    private func open() async {
        // Let a start receipt arrive even if the viewer dismisses the player during negotiation.
        // This lets us release the resulting server session without recording any watch progress.
        #if os(tvOS)
        let formFactor = "tv"
        #else
        let formFactor = horizontalSizeClass == .regular ? "tablet" : "phone"
        #endif
        let pending = Task {
            try await client.startPlayback(presentation.title, startSeconds: presentation.start, formFactor: formFactor)
        }
        do {
            let result = try await pending.value
            if Task.isCancelled || didClose {
                try? await result.stop(playerSeconds: nil)
                return
            }
            playback = result
            await install(result.plan, autoPlay: true)
            guard !didClose else { return }
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 10, preferredTimescale: 1_000),
                                                          queue: .main) { time in
                Task { @MainActor in
                    guard !didClose, qualityOperation == nil, player.timeControlStatus == .playing,
                          time.seconds.isFinite else { return }
                    hasPlayed = true
                    try? await result.progress(playerSeconds: time.seconds, paused: false)
                }
            }
            pauseObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { observed, _ in
                let status = observed.timeControlStatus
                Task { @MainActor in
                    guard !didClose, qualityOperation == nil else { return }
                    if status == .playing { hasPlayed = true }
                    if status == .paused, hasPlayed {
                        try? await result.progress(playerSeconds: player.currentTime().seconds, paused: true)
                    }
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !didClose else { return }
            isPreparing = false
            if onSessionError(error) {
                dismiss()
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func changeQuality(_ selection: SiloPlaybackQuality) {
        guard selection != quality, qualityOperation == nil, let playback else { return }
        let position = player.currentTime().seconds
        let wasPlaying = player.timeControlStatus != .paused
        qualityOperation = Task {
            defer { qualityOperation = nil }
            player.pause()
            do {
                let plan = try await playback.changeQuality(selection, playerSeconds: position)
                guard !didClose else { return }
                quality = selection
                await install(plan, autoPlay: wasPlaying)
            } catch is CancellationError {
                if !didClose, wasPlaying { player.play() }
            } catch {
                guard !didClose else { return }
                if !onSessionError(error) {
                    qualityError = error.localizedDescription
                    if wasPlaying { player.play() }
                }
            }
        }
    }

    private func install(_ plan: SiloPlaybackPlan, autoPlay: Bool) async {
        isPreparing = true
        errorMessage = nil
        itemObservation = nil
        let item = AVPlayerItem(url: plan.url)
        activePlan = plan
        player.replaceCurrentItem(with: item)
        itemObservation = item.observe(\.status, options: [.initial, .new]) { observed, _ in
            let status = observed.status
            let message = observed.error?.localizedDescription
            Task { @MainActor in
                guard !didClose, player.currentItem === item else { return }
                switch status {
                case .readyToPlay: isPreparing = false
                case .failed:
                    isPreparing = false
                    errorMessage = message ?? "This stream couldn’t be played."
                default: break
                }
            }
        }
        if plan.startSeconds > 0 {
            let start = CMTime(seconds: plan.startSeconds, preferredTimescale: 1_000)
            _ = await player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if autoPlay, !didClose { player.play() }
    }

    private func close() {
        guard !didClose else { return }
        didClose = true
        qualityOperation?.cancel()
        itemObservation = nil
        pauseObservation = nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        let position = hasPlayed ? player.currentTime().seconds : nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let playback {
            let plan = activePlan
            Task { try? await playback.stop(playerSeconds: position, plan: plan) }
        }
        playback = nil
    }
}
