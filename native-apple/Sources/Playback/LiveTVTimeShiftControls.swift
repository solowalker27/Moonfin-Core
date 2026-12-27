import SwiftUI

struct LiveTVTimeShiftButton: View {
    let session: NativePlayerSession
    let onInteraction: () -> Void
    @State private var showsTimeline = false

    var body: some View {
        Button("Live TV Timeline", systemImage: "clock.arrow.circlepath") {
            onInteraction()
            showsTimeline = true
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .accessibilityIdentifier("playback.liveTVTimeline")
        #if os(tvOS)
        .sheet(isPresented: $showsTimeline) {
            NavigationStack {
                LiveTVTimeShiftPanel(session: session, onInteraction: onInteraction)
            }
        }
        #else
        .popover(isPresented: $showsTimeline) {
            LiveTVTimeShiftPanel(session: session, onInteraction: onInteraction)
                .presentationCompactAdaptation(.popover)
        }
        #endif
    }
}

struct LiveTVTimeShiftPanel: View {
    #if os(tvOS)
    @Environment(\.dismiss) private var dismiss
    #endif
    let session: NativePlayerSession
    let onInteraction: () -> Void
    @State private var scrubPosition: Double?
    #if os(iOS)
    @State private var skipBurst = LiveTVSkipBurst()
    #endif
    private var playbackSkips = PlaybackSkipPreferences()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Live TV Timeline").font(.headline)
            if let state = session.liveTVTimeShift {
                let position = state.window.clamped(scrubPosition ?? skipPreview ?? state.position)
                #if os(tvOS)
                ProgressView(value: state.window.fraction(at: position))
                #else
                Slider(value: scrubValue(in: state), in: state.window.start...state.window.edge) {
                    Text("Replay Buffer")
                } minimumValueLabel: {
                    Image(systemName: "clock")
                } maximumValueLabel: {
                    Image(systemName: "dot.radiowaves.left.and.right")
                } onEditingChanged: { editing in
                    if editing {
                        cancelSkips()
                        onInteraction()
                    } else if let position = scrubPosition {
                        scrubPosition = nil
                        seek(.position(position))
                    }
                }
                .disabled(session.isSeekingLiveTV)
                .accessibilityIdentifier("playback.liveTVScrubber")
                #endif
                let status = status(in: state.window, at: position)
                Label(status, systemImage: state.window.isAtLive(at: position) ? "dot.radiowaves.left.and.right" : "clock")
                    .font(.subheadline.monospacedDigit())
                    .accessibilityIdentifier("playback.liveTVStatus")

                HStack(spacing: 12) {
                    Button(playbackSkips.backward.title(for: .backward), systemImage: playbackSkips.backward.symbol(for: .backward)) {
                        skip(.backward)
                    }
                        .labelStyle(.iconOnly)
                        .disabled(position <= state.window.start + 0.5)
                        .accessibilityIdentifier("playback.liveTVRewind")
                    Button(playbackSkips.forward.title(for: .forward), systemImage: playbackSkips.forward.symbol(for: .forward)) {
                        skip(.forward)
                    }
                        .labelStyle(.iconOnly)
                        .disabled(position >= state.window.edge - 0.5)
                        .accessibilityIdentifier("playback.liveTVForward")
                    Button("Go Live", systemImage: "dot.radiowaves.left.and.right") {
                        cancelSkips()
                        seek(.live)
                    }
                        .accessibilityIdentifier("playback.liveTVGoLive")
                }
                .buttonStyle(.bordered)
                .disabled(session.isSeekingLiveTV)
            } else {
                Text("This stream has no rewind window.").foregroundStyle(.secondary)
            }
        }
        .padding(20)
        #if os(tvOS)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .onPlayPauseCommand(perform: session.togglePlayback)
        .onExitCommand { dismiss() }
        #else
        .frame(idealWidth: 310)
        .task(id: skipBurst.target) { await commitSkips() }
        .onChange(of: session.liveTVTimeShift != nil) { _, hasWindow in
            if !hasWindow { cancelSkips() }
        }
        #endif
    }

    private func scrubValue(in state: LiveTVTimeShiftState) -> Binding<Double> {
        Binding(get: { state.window.clamped(scrubPosition ?? skipPreview ?? state.position) }, set: { scrubPosition = $0 })
    }

    private var skipPreview: Double? {
        #if os(iOS)
        skipBurst.target
        #else
        nil
        #endif
    }

    private func skip(_ direction: PlaybackSkipDirection) {
        let offset = playbackSkips.offset(for: direction)
        #if os(iOS)
        guard let state = session.liveTVTimeShift else { return }
        onInteraction()
        skipBurst.append(offset, from: state.position, in: state.window)
        #else
        seek(.skip(offset))
        #endif
    }

    private func cancelSkips() {
        #if os(iOS)
        skipBurst.cancel()
        #endif
    }

    #if os(iOS)
    private func commitSkips() async {
        guard let preview = skipBurst.target, let item = session.player.currentItem else { return }
        do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
        guard !Task.isCancelled, session.player.currentItem === item, skipBurst.target == preview,
              let state = session.liveTVTimeShift, let target = skipBurst.destination(in: state.window) else { return }
        await session.seekLiveTV(.position(target))
        if skipBurst.target == preview { cancelSkips() }
    }
    #endif

    private func seek(_ action: LiveTVSeekAction) {
        onInteraction()
        Task { await session.seekLiveTV(action) }
    }

    private func status(in window: LiveTVSeekWindow, at position: Double) -> String {
        if window.isAtLive(at: position) { return "Live" }
        let seconds = window.behindLive(at: position).rounded(.down)
        let delay = Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
        return "\(delay) behind live"
    }
}
