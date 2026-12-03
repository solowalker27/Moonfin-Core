import SwiftUI

struct LiveTVTimeShiftButton: View {
    let session: NativePlayerSession
    @State private var showsTimeline = false

    var body: some View {
        Button("Live TV Timeline", systemImage: "clock.arrow.circlepath") {
            showsTimeline = true
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .accessibilityIdentifier("playback.liveTVTimeline")
        #if os(tvOS)
        .sheet(isPresented: $showsTimeline) {
            NavigationStack {
                LiveTVTimeShiftPanel(session: session)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showsTimeline = false }
                        }
                    }
            }
        }
        #else
        .popover(isPresented: $showsTimeline) {
            LiveTVTimeShiftPanel(session: session)
                .presentationCompactAdaptation(.popover)
        }
        #endif
    }
}

private struct LiveTVTimeShiftPanel: View {
    let session: NativePlayerSession
    @State private var scrubPosition: Double?
    private var playbackSkips = PlaybackSkipPreferences()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Live TV Timeline").font(.headline)
            if let state = session.liveTVTimeShift {
                let position = state.window.clamped(scrubPosition ?? state.position)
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
                    if !editing, let position = scrubPosition {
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
                        seek(.skip(playbackSkips.offset(for: .backward)))
                    }
                        .labelStyle(.iconOnly)
                        .disabled(position <= state.window.start + 0.5)
                        .accessibilityIdentifier("playback.liveTVRewind")
                    Button(playbackSkips.forward.title(for: .forward), systemImage: playbackSkips.forward.symbol(for: .forward)) {
                        seek(.skip(playbackSkips.offset(for: .forward)))
                    }
                        .labelStyle(.iconOnly)
                        .disabled(position >= state.window.edge - 0.5)
                        .accessibilityIdentifier("playback.liveTVForward")
                    Button("Go Live", systemImage: "dot.radiowaves.left.and.right") { seek(.live) }
                        .accessibilityIdentifier("playback.liveTVGoLive")
                }
                .buttonStyle(.bordered)
                .disabled(session.isSeekingLiveTV)
            } else {
                Text("This stream has no rewind window.").foregroundStyle(.secondary)
            }
        }
        .padding(20)
        #if os(iOS)
        .frame(idealWidth: 310)
        #endif
    }

    private func scrubValue(in state: LiveTVTimeShiftState) -> Binding<Double> {
        Binding(get: { state.window.clamped(scrubPosition ?? state.position) }, set: { scrubPosition = $0 })
    }

    private func seek(_ action: LiveTVSeekAction) {
        Task { await session.seekLiveTV(action) }
    }

    private func status(in window: LiveTVSeekWindow, at position: Double) -> String {
        if window.isAtLive(at: position) { return "Live" }
        let seconds = window.behindLive(at: position).rounded(.down)
        let delay = Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
        return "\(delay) behind live"
    }
}
