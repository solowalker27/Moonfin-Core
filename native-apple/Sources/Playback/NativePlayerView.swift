import AVKit
import SwiftUI

struct NativePlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CaptionAppearance.storageKey) private var captionAppearanceData = Data()
    @AppStorage(CaptionProfiles.alternateKey) private var hdrCaptionAppearanceData = Data()
    @AppStorage(CaptionProfiles.separateHDRKey) private var separatesHDRCaptionAppearance = false
    @State private var session: NativePlayerSession
    @State private var showsNavigation = false
    @State private var showsPlaybackInformation = false
    let onFinish: () -> Void
    let onReplay: (() -> Void)?
    let onClose: (() -> Void)?
    let syncPlay: SyncPlayPlayback?
    let watchParty: MoonbaseWatchPartyPlayer?
    private var synchronized: Bool { syncPlay != nil || watchParty != nil }
    let remoteSignal: RemotePlaybackSignal?

    init(
        request: PlaybackRequest,
        onFinish: @escaping () -> Void = {},
        onPosition: ((Int64) -> Void)? = nil,
        onReplay: (() -> Void)? = nil,
        onActivity: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        syncPlay: SyncPlayPlayback? = nil,
        watchParty: MoonbaseWatchPartyPlayer? = nil,
        remoteSignal: RemotePlaybackSignal? = nil
    ) {
        _session = State(initialValue: NativePlayerSession(
            request: request, onPosition: onPosition, onActivity: onActivity, startsPaused: syncPlay != nil || watchParty != nil
        ))
        self.onFinish = onFinish
        self.onReplay = onReplay
        self.onClose = onClose
        self.syncPlay = syncPlay
        self.watchParty = watchParty
        self.remoteSignal = remoteSignal
    }

    var body: some View {
        let offersNavigation = !synchronized && session.offersNavigation
        let subtitleTracks = session.externalSubtitleTracks
        let hasPlaybackInformation = session.playbackInformation != nil
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: session.player)
                .ignoresSafeArea()
                .allowsHitTesting(!synchronized && !session.isFinished && session.prompt == nil)
                .accessibilityHidden(synchronized)
                .accessibilityIdentifier("playback-screen")

            if session.isLoading {
                ProgressView("Preparing \(session.request.title)…")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if session.isFinished {
                if synchronized {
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
                if !synchronized && session.liveTVTimeShift != nil {
                    LiveTVTimeShiftButton(session: session)
                }
                if !subtitleTracks.isEmpty {
                    NativeSubtitleMenu(session: session)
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
            if let marker = session.marker, !synchronized {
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
            } else if let watchParty {
                MoonbaseWatchPartyControls(playback: watchParty)
            }
        }
        .overlay(alignment: .bottom) {
            NativeSubtitleOverlay(session: session, primaryAppearance: CaptionProfiles(
                standard: captionAppearanceData, alternate: hdrCaptionAppearanceData, separateHDR: separatesHDRCaptionAppearance
            ).appearance(isHDR: session.playbackInformation?.usesHDRCaptionProfile == true))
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
        .interactiveDismissDisabled(synchronized)
        .task {
            if let syncPlay {
                await syncPlay.coordinator.play(session, selection: syncPlay.selection)
            } else if let watchParty {
                await watchParty.follow(session)
            } else {
                await session.start()
            }
        }
        .task(id: remoteSignal?.id) {
            guard !synchronized, let command = remoteSignal?.command else { return }
            switch command {
            case .pause: session.player.pause()
            case .resume: session.player.play()
            case .toggle:
                if session.player.timeControlStatus == .paused { session.player.play() }
                else { session.player.pause() }
            case .seek(let ticks):
                await session.seekFromNavigation(to: Double(ticks) / 10_000_000)
            case .skip(let seconds):
                let position = max(0, session.navigationPosition + seconds)
                await session.seekFromNavigation(to: min(position, session.navigationDuration ?? position))
            case .previous, .next, .stop: break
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
