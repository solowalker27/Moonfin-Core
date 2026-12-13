#if os(iOS)
import SwiftUI

struct VideoPlaybackTimelineOverlay: View {
    @AppStorage(VideoPlaybackTimePreferences.storageKey) private var data = Data()
    let session: NativePlayerSession
    let isVisible: Bool
    let onInteraction: (PlaybackSurfaceInteraction) -> Void

    var body: some View {
        let layout = VideoPlaybackTimePreferences(data: data).layout(for: session.request.accountID)
        if layout.isEnabled, isVisible, let duration = session.navigationDuration {
            GeometryReader { geometry in
                let isWide = geometry.size.width > geometry.size.height
                // Reserve space for AVKit's play, rewind, and fast-forward controls in landscape.
                let sideLane = (geometry.size.width - 390) / 2
                let width = isWide ? max(144, sideLane - 16) : geometry.size.width - 32
                VideoPlaybackTimelineView(session: session, layout: layout, duration: duration, onInteraction: onInteraction)
                    .frame(width: max(1, min(width, 460)))
                    .frame(maxWidth: .infinity, alignment: isWide ? .leading : .center)
                    .padding(.leading, isWide ? 16 : 0)
                    .padding(.top, 110)
            }
        }
    }
}

private struct VideoPlaybackTimelineView: View {
    @Environment(\.locale) private var locale
    @State private var target: Double?
    @State private var isEditing = false
    @State private var isSeeking = false

    let session: NativePlayerSession
    let layout: VideoPlaybackTimeLayout
    let duration: Double
    let onInteraction: (PlaybackSurfaceInteraction) -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let position = min(duration, target ?? session.navigationPosition)
            let clock = VideoPlaybackTimeClock(position: position, duration: duration,
                                                rate: Double(session.videoPlaybackSpeed.rawValue),
                                                now: context.date, locale: locale)
            VStack(spacing: 2) {
                labels(VideoPlaybackTimeLayout.Position.above, clock: clock)
                Slider(value: Binding(get: { min(duration, target ?? session.navigationPosition) },
                                      set: updateTarget), in: 0...duration, onEditingChanged: edit) {
                    Text("Playback Position")
                }
                .accessibilityValue(MusicPlaybackTimeDisplay.duration(position))
                .accessibilityIdentifier("playback.videoTimeline.slider")
                .disabled(isSeeking)
                labels(VideoPlaybackTimeLayout.Position.below, clock: clock)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        }
        .onDisappear {
            if isEditing { onInteraction(.drag(false)) }
        }
    }

    @ViewBuilder
    private func labels(_ positions: [VideoPlaybackTimeLayout.Position], clock: VideoPlaybackTimeClock) -> some View {
        if positions.contains(where: { layout[$0] != .none }) {
            HStack(spacing: 6) {
                ForEach(Array(positions.enumerated()), id: \.element) { index, position in
                    let alignment: Alignment = [.leading, .center, .trailing][index]
                    label(clock.label(for: layout[position]), position: position)
                        .frame(maxWidth: .infinity, alignment: alignment)
                }
            }
            .font(.caption.monospacedDigit())
            .lineLimit(2)
            .minimumScaleFactor(0.75)
        }
    }

    private func label(_ value: VideoPlaybackTimeClock.Label?, position: VideoPlaybackTimeLayout.Position) -> some View {
        Group {
            switch value {
            case .text(let time): Text(verbatim: time)
            case .endsAt(let time): Text("Ends at \(time)")
            case nil: Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("playback.videoTimeline.\(position.rawValue)")
    }

    private func edit(_ active: Bool) {
        isEditing = active
        onInteraction(.drag(active))
        if !active { seekToTarget() }
    }

    private func updateTarget(_ position: Double) {
        target = position
        if !isEditing { seekToTarget() }
    }

    private func seekToTarget() {
        guard let target, !isSeeking else { return }
        isSeeking = true
        onInteraction(.controls)
        Task {
            await session.seekFromNavigation(to: target)
            self.target = nil
            isSeeking = false
        }
    }
}

struct VideoPlaybackTimeSettingsView: View {
    let accounts: Accounts
    let accountID: String
    @AppStorage(VideoPlaybackTimePreferences.storageKey) private var data = Data()

    var body: some View {
        Form {
            Section {
                Toggle("Show Video Timeline", isOn: selection(\.isEnabled))
                    .accessibilityIdentifier("settings.videoTimeline.enabled")
            } footer: {
                Text("Adds a second progress bar with your chosen time labels to the standard iPhone and iPad video player.")
            }
            Section("Above the progress bar") {
                pickers(VideoPlaybackTimeLayout.Position.above)
            }
            Section("Below the progress bar") {
                pickers(VideoPlaybackTimeLayout.Position.below)
            }
        }
        .navigationTitle("Video Timeline")
    }

    private func pickers(_ positions: [VideoPlaybackTimeLayout.Position]) -> some View {
        ForEach(positions) { position in
            Picker(position.title, selection: selection(\.[position])) {
                ForEach(VideoPlaybackTimeSlot.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("settings.videoTimeline.\(position.rawValue)")
        }
    }

    private func selection<Value>(_ property: WritableKeyPath<VideoPlaybackTimeLayout, Value>) -> Binding<Value> {
        let revision = accounts.activeProfileRevision
        return Binding {
            VideoPlaybackTimePreferences(data: data).layout(for: accountID)[keyPath: property]
        } set: { value in
            guard accounts.activeProfileRevision == revision,
                  (accounts.active?.accountID ?? "demo") == accountID else { return }
            var preferences = VideoPlaybackTimePreferences(data: data)
            var layout = preferences.layout(for: accountID)
            layout[keyPath: property] = value
            preferences.set(layout, for: accountID)
            data = preferences.data
        }
    }
}
#endif
