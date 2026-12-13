import SwiftUI

struct AudioNowPlayingView: View {
    let session: NativePlayerSession
    let hasNextAudioItem: Bool
    let nextAudioItem: () -> Void
    let showControls: () -> Void

    @Environment(\.locale) private var locale
    @AppStorage(MusicPlaybackTimePreferences.storageKey) private var musicTimeData = Data()
    private var playbackSkips = PlaybackSkipPreferences()
    @State private var cover: CGImage?
    @State private var scrubbedPosition: Double?
    @State private var isScrubbing = false
    @State private var isApplyingPosition = false

    var body: some View {
        GeometryReader { geometry in
            let size = max(100, min(360, geometry.size.width - 48, geometry.size.height * 0.46))
            ScrollView {
                VStack(spacing: 20) {
                    coverArt(size: size)
                    Text(session.request.title)
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("playback.audio.title")
                    if let chapter = session.currentAudioChapter {
                        chapterControls(chapter)
                    }
                    timeline
                    transport
                    if session.offersAudiobookControls { additionalControls }
                }
                .frame(maxWidth: 540)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.top, 58)
        .padding(.bottom, 24)
        .task { await loadArtwork() }
        #if os(tvOS)
        .onPlayPauseCommand(perform: session.togglePlayback)
        #endif
    }

    private func coverArt(size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24).fill(.regularMaterial)
            if let cover {
                Image(cover, scale: 1, label: Text("Cover Art"))
                    .resizable()
                    .scaledToFit()
                    .accessibilityIdentifier("playback.audio.cover")
            } else {
                Image(systemName: session.offersAudiobookControls ? "book.closed" : "music.note")
                    .font(.system(size: size / 4, weight: .regular))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 24))
    }

    private func chapterControls(_ chapter: PlaybackChapter) -> some View {
        HStack(spacing: 14) {
            Button("Previous chapter", systemImage: "backward.end") {
                Task { await session.skipAudioChapter(forward: false) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .accessibilityIdentifier("playback.audio.chapter.previous")

            Text(chapter.title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .accessibilityIdentifier("playback.audio.chapter.current")

            Button("Next chapter", systemImage: "forward.end") {
                if session.hasNextAudioChapter {
                    Task { await session.skipAudioChapter(forward: true) }
                } else {
                    nextAudioItem()
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .disabled(!session.hasNextAudioChapter && !hasNextAudioItem)
            .accessibilityIdentifier("playback.audio.chapter.next")
        }
    }

    private var position: Double { scrubbedPosition ?? session.audiobookPlaybackState.position }

    private var timeline: some View {
        let state = session.audiobookPlaybackState
        return VStack(spacing: 6) {
            if let duration = state.duration {
                #if os(iOS)
                Slider(value: Binding(
                    get: { min(position, duration) },
                    set: { value in
                        if isScrubbing {
                            scrubbedPosition = value
                        } else {
                            seek(to: value)
                        }
                    }
                ), in: 0...duration, onEditingChanged: scrub) {
                    Text("Playback Position")
                }
                .disabled(isApplyingPosition)
                .accessibilityValue(timeText(position))
                .accessibilityIdentifier("playback.audio.transport.position")
                #else
                ProgressView(value: min(position, duration), total: duration)
                    .accessibilityLabel("Playback Position")
                    .accessibilityValue(timeText(position))
                    .accessibilityIdentifier("playback.audio.transport.position")
                #endif
            }

            HStack {
                timeText(position)
                    .accessibilityLabel("Elapsed")
                    .accessibilityValue(timeText(position))
                    .accessibilityIdentifier("playback.audio.elapsed")
                Spacer()
                if !session.offersAudiobookControls {
                    musicTrailingTime(rate: state.rate, duration: state.duration)
                } else if let remaining = state.remaining(at: position) {
                    timeText(-remaining)
                        .accessibilityLabel("Remaining")
                        .accessibilityValue(timeText(remaining))
                        .accessibilityIdentifier("playback.audio.remaining")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func musicTrailingTime(rate: Double, duration: Double?) -> some View {
        let mode = MusicPlaybackTimePreferences(data: musicTimeData).mode(for: session.request.accountID)
        if mode == .endsAt {
            TimelineView(.periodic(from: .now, by: 1)) { clock in
                musicTrailingLabel(mode.trailing(position: position, duration: duration, rate: rate,
                                                 now: clock.date, locale: locale))
            }
        } else {
            musicTrailingLabel(mode.trailing(position: position, duration: duration, rate: rate, now: .now, locale: locale))
        }
    }

    private func musicTrailingLabel(_ label: MusicPlaybackTimeDisplay.Label) -> some View {
        let text: Text
        let hint: Text
        switch label {
        case .duration(let value):
            text = Text(verbatim: value)
            hint = Text("Total duration")
        case .remaining(let value):
            text = Text(verbatim: "-\(value)")
            hint = Text("Time remaining")
        case .endsAt(let value):
            text = Text("Ends at \(value)")
            hint = Text("Estimated finish")
        }
        return text.accessibilityHint(hint).accessibilityIdentifier("playback.music.trailingTime")
    }

    private var transport: some View {
        HStack(spacing: 22) {
            Button(playbackSkips.backward.title(for: .backward), systemImage: playbackSkips.backward.symbol(for: .backward)) {
                Task { await session.seekRelative(by: playbackSkips.offset(for: .backward)) }
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("playback.audio.transport.back")

            Button {
                session.togglePlayback()
            } label: {
                if session.audiobookPlaybackState.isPlaying {
                    Label("Pause", systemImage: "pause.fill")
                } else {
                    Label("Play", systemImage: "play.fill")
                }
            }
            .buttonStyle(.glassProminent)
            .accessibilityIdentifier("playback.audio.transport.toggle")

            Button(playbackSkips.forward.title(for: .forward), systemImage: playbackSkips.forward.symbol(for: .forward)) {
                Task { await session.seekRelative(by: playbackSkips.offset(for: .forward)) }
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("playback.audio.transport.forward")
        }
        .labelStyle(.iconOnly)
        .controlSize(.large)
    }

    private var additionalControls: some View {
        HStack(spacing: 14) {
            Button("Audiobook Controls", systemImage: "slider.horizontal.3", action: showControls)
                .buttonStyle(.glass)
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("playback.audio.controls")

            if let timer = session.audiobookSleepStatus {
                Label {
                    timeText(Double(timer.remainingSeconds))
                } icon: {
                    Image(systemName: timer.isSuspended ? "pause" : "timer")
                }
                .font(.caption.monospacedDigit())
                .accessibilityLabel("Sleep timer")
                .accessibilityValue(timeText(Double(timer.remainingSeconds)))
            }
        }
    }

    private func timeText(_ seconds: Double) -> Text {
        if !session.offersAudiobookControls { return Text(verbatim: MusicPlaybackTimeDisplay.duration(seconds)) }
        return Text(Duration.seconds(seconds), format: .time(pattern: .hourMinuteSecond))
    }

    #if os(iOS)
    private func scrub(_ editing: Bool) {
        isScrubbing = editing
        if !editing, let scrubbedPosition { seek(to: scrubbedPosition) }
    }

    private func seek(to position: Double) {
        guard !isApplyingPosition else { return }
        scrubbedPosition = position
        isApplyingPosition = true
        Task {
            await session.seekFromNavigation(to: position)
            scrubbedPosition = nil
            isApplyingPosition = false
        }
    }
    #endif

    private func loadArtwork() async {
        let artworkURL = session.request.audiobookArtworkURL ?? session.request.nextUpArtworkURL
        if let data = await AudiobookArtwork.data(at: artworkURL),
           let image = AudiobookArtwork.image(from: data), !Task.isCancelled {
            cover = image
        } else if let data = await AudiobookArtwork.embedded(in: session.request.localURL),
                  let image = AudiobookArtwork.image(from: data), !Task.isCancelled {
            cover = image
        }
    }
}

#if os(iOS)
struct MusicPlaybackTimePicker: View {
    let accounts: Accounts
    let accountID: String

    @AppStorage(MusicPlaybackTimePreferences.storageKey) private var data = Data()

    var body: some View {
        let revision = accounts.activeProfileRevision
        let selection = Binding {
            MusicPlaybackTimePreferences(data: data).mode(for: accountID)
        } set: { mode in
            guard accounts.activeProfileRevision == revision, (accounts.active?.accountID ?? "demo") == accountID else { return }
            var current = MusicPlaybackTimePreferences(data: data)
            current.set(mode, for: accountID)
            data = current.data
        }
        Picker("Music Playback Time", selection: selection) {
            ForEach(MusicPlaybackTimeDisplay.allCases) { Text($0.title).tag($0) }
        }
        .accessibilityHint("Choose what is shown on the right side of the music progress bar.")
        .accessibilityIdentifier("settings.playback.musicTime")
    }
}
#endif
