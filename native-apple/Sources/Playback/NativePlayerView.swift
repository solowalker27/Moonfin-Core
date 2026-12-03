import AVKit
import SwiftUI

struct NativePlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CaptionAppearance.storageKey) private var captionAppearanceData = Data()
    @State private var session: NativePlayerSession
    @State private var showsNavigation = false
    @State private var showsPlaybackInformation = false
    let onFinish: () -> Void
    let onReplay: (() -> Void)?
    let onClose: (() -> Void)?
    let syncPlay: SyncPlayPlayback?

    init(
        request: PlaybackRequest,
        onFinish: @escaping () -> Void = {},
        onPosition: ((Int64) -> Void)? = nil,
        onReplay: (() -> Void)? = nil,
        onActivity: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        syncPlay: SyncPlayPlayback? = nil
    ) {
        _session = State(initialValue: NativePlayerSession(
            request: request, onPosition: onPosition, onActivity: onActivity, startsPaused: syncPlay != nil
        ))
        self.onFinish = onFinish
        self.onReplay = onReplay
        self.onClose = onClose
        self.syncPlay = syncPlay
    }

    var body: some View {
        let offersNavigation = syncPlay == nil && session.offersNavigation
        let subtitleTracks = session.externalSubtitleTracks
        let hasPlaybackInformation = session.playbackInformation != nil
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: session.player)
                .ignoresSafeArea()
                .allowsHitTesting(syncPlay == nil && !session.isFinished && session.prompt == nil)
                .accessibilityHidden(syncPlay != nil)
                .accessibilityIdentifier("playback-screen")

            if session.isLoading {
                ProgressView("Preparing \(session.request.title)…")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if session.isFinished {
                if syncPlay != nil {
                    ProgressView("Waiting for the group…").tint(.white).foregroundStyle(.white)
                } else {
                    VStack(spacing: 16) {
                        Text(session.request.title).font(.headline)
                        Button("Play Again", systemImage: "arrow.counterclockwise") {
                            if let onReplay {
                                onReplay()
                            } else {
                                Task { await session.replay() }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                }
            }
        }
        .overlay(alignment: .topLeading) {
            HStack {
                if offersNavigation {
                    Button("Playback Timeline", systemImage: "film.stack") {
                        session.pauseForNavigation()
                        showsNavigation = true
                    }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("playback.timeline.open")
                }
                if !subtitleTracks.isEmpty {
                    Menu {
                        Picker("External Subtitles", selection: Binding(
                            get: { session.selectedExternalSubtitle },
                            set: session.selectExternalSubtitle
                        )) {
                            Text("Off").tag(nil as Int?)
                            ForEach(subtitleTracks) { track in Text(track.title).tag(Optional(track.id)) }
                        }
                    } label: {
                        Label("External Subtitles", systemImage: "captions.bubble")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("playback.externalSubtitles")
                }
                if hasPlaybackInformation {
                    Button("Playback Info", systemImage: "info.circle") { showsPlaybackInformation = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("playback.information.open")
                }
                #if os(iOS)
                if !session.isLoading && !session.isFinished && session.prompt == nil {
                    AirPlayRoutePicker(prioritizesVideo: !session.request.isAudio)
                        .frame(width: 44, height: 44)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityIdentifier("playback.airPlay")
                }
                #endif
                if session.request.isAudio {
                    if let client = PlaybackLyricsClient(playback: session.request) {
                        PlaybackLyricsButton(client: client, session: session)
                    }
                    Text(session.request.title)
                        .font(.headline)
                }
            }
            .padding()
        }
        .overlay(alignment: .topTrailing) {
            Button("Close Player", systemImage: "xmark") {
                close()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .accessibilityIdentifier("playback-close")
            .padding()
        }
        .overlay(alignment: .bottomTrailing) {
            if let marker = session.marker, syncPlay == nil {
                Button(marker.title, systemImage: "forward.end") {
                    Task { await session.skipMarker() }
                }
                .buttonStyle(.glass)
                .padding(.horizontal)
                .padding(.bottom, 64)
            }
        }
        .overlay(alignment: .bottom) {
            if let syncPlay {
                SyncPlayControls(playback: syncPlay, player: session)
            }
        }
        .overlay(alignment: .bottom) {
            if let subtitleText = session.subtitleText {
                let appearance = CaptionAppearance(data: captionAppearanceData)
                GeometryReader { geometry in
                    VStack {
                        Spacer(minLength: 0)
                        NativeCaptionText(text: subtitleText, appearance: appearance)
                            .padding(.horizontal)
                            .padding(.bottom, 44 + geometry.size.height * appearance.renderedOffset)
                            .accessibilityIdentifier("playback.subtitleText")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(.dark)
        #if os(tvOS)
        .onExitCommand(perform: close)
        #endif
        .sheet(isPresented: $showsNavigation, onDismiss: session.resumeAfterNavigation) {
            PlaybackNavigationView(session: session)
        }
        .sheet(isPresented: $showsPlaybackInformation) {
            PlaybackInformationView(session: session)
        }
        .interactiveDismissDisabled(syncPlay != nil)
        .task {
            if let syncPlay {
                await syncPlay.coordinator.play(session, selection: syncPlay.selection)
            } else {
                await session.start()
            }
        }
        .onDisappear { session.stop() }
        .onChange(of: session.isFinished) { _, finished in
            if finished { onFinish() }
        }
        .alert("SyncPlay", isPresented: Binding(
            get: { syncPlay?.coordinator.error != nil },
            set: { if !$0 { syncPlay?.coordinator.error = nil } }
        )) {
            Button("OK", role: .cancel) { syncPlay?.coordinator.error = nil }
        } message: {
            Text(syncPlay?.coordinator.error ?? "")
        }
        .alert("Subtitles Unavailable", isPresented: Binding(
            get: { session.subtitleError != nil },
            set: { if !$0 { session.subtitleError = nil } }
        ), presenting: session.subtitleError) { _ in
            Button("OK") { session.subtitleError = nil }
        } message: { error in
            Text(error)
        }
        .alert(
            session.prompt?.title ?? "",
            isPresented: Binding(get: { session.prompt != nil }, set: { _ in }),
            presenting: session.prompt
        ) { prompt in
            switch prompt {
            case .edit:
                Button("Play Without Edits") {
                    Task { await session.playWithoutEdits() }
                }
            case .playback(_, let canTranscode):
                if canTranscode {
                    Button("Try Server Transcoding") {
                        Task { await session.start(transcode: true) }
                    }
                }
            }
            Button("Close Player", role: .cancel) { close() }
        } message: { prompt in
            Text(prompt.message)
        }
    }

    private func close() {
        if let syncPlay {
            syncPlay.stop()
            return
        }
        session.stop()
        if let onClose { onClose() } else { dismiss() }
    }
}
