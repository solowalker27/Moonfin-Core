import SwiftUI

struct AudioNowPlayingView: View {
    let session: NativePlayerSession
    let hasNextAudioItem: Bool
    let nextAudioItem: () -> Void
    let showControls: () -> Void
    var canAdvanceCurrentFile = false
    var canEndCurrentFile = false
    var audiobookFileStopRejected = false
    var albumTrackControls: AlbumTrackControls?
    var albumRepeat: Binding<PlaybackQueue.AlbumRepeatMode>?

    struct AlbumTrackControls {
        let isPending: Bool
        let step: (PlaybackQueue.AdjacentDirection) -> Void
    }

    @Environment(\.locale) private var locale
    @AppStorage(MusicPlaybackTimePreferences.storageKey) private var musicTimeData = Data()
    private var playbackSkips = PlaybackSkipPreferences()
    @State private var scrubbedPosition: Double?
    @State private var isScrubbing = false
    @State private var isApplyingPosition = false
    #if os(tvOS)
    @State private var addedBookmarkPosition: Int64?
    @State private var noteDraft: AudiobookNoteDraft?
    #endif

    var body: some View {
        GeometryReader { geometry in
            let size = max(100, min(360, geometry.size.width - 48, geometry.size.height * 0.46))
            #if os(tvOS)
            if isJellyfinAudiobook {
                audiobookList(coverSize: size)
            } else {
                scrollingPlayer(coverSize: size, height: geometry.size.height)
            }
            #else
            scrollingPlayer(coverSize: size, height: geometry.size.height)
            #endif
        }
        .padding(.top, 58)
        .padding(.bottom, 24)
        #if os(tvOS)
        .onPlayPauseCommand(perform: session.togglePlayback)
        .sheet(item: $noteDraft, onDismiss: session.resumeAfterNavigation) { draft in
            AudiobookNoteEditor(draft: draft) { body in
                AudiobookSavedPlacesStore.production.saveNote(body, at: draft.position, for: session.request)
            }
        }
        #endif
    }

    private func scrollingPlayer(coverSize: CGFloat, height: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: 20) {
                heading(coverSize: coverSize)
                if let chapter = session.currentAudioChapter {
                    chapterControls(chapter)
                }
                timeline
                transport
                if let albumRepeat {
                    AlbumRepeatButton(mode: albumRepeat)
                        .disabled(albumTrackControls?.isPending == true)
                }
                if session.offersAudiobookControls { additionalControls }
                #if os(tvOS)
                quickSavedPlaces
                #endif
            }
            .frame(maxWidth: 540)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, minHeight: height)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func heading(coverSize: CGFloat) -> some View {
        VStack(spacing: 20) {
            AudioPlaybackCover(request: session.request, size: coverSize, usesBookPlaceholder: session.offersAudiobookControls)
            Text(session.request.title)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("playback.audio.title")
        }
    }

    #if os(tvOS)
    private var isJellyfinAudiobook: Bool {
        let request = session.request
        return request.serverKind == .jellyfin && request.isAudiobook && request.serverURL != nil
            && request.localURL == nil && !request.isLive
    }

    private func audiobookList(coverSize: CGFloat) -> some View {
        List {
            heading(coverSize: coverSize)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            if let chapter = session.currentAudioChapter {
                Section {
                    previousChapterButton
                    nextChapterButton
                } header: {
                    chapterLabel(chapter)
                } footer: {
                    audiobookStopRejection
                }
            }
            timeline
            transport
            if session.navigation.chapters.isEmpty, canAdvanceCurrentFile {
                Section {
                    Button("Next File", systemImage: "forward.end", action: nextAudioItem)
                        .accessibilityIdentifier("playback.audiobook.file.next")
                } footer: {
                    audiobookStopRejection
                }
            } else if session.navigation.chapters.isEmpty, canEndCurrentFile {
                Button("Finish Audiobook", systemImage: "forward.end", action: nextAudioItem)
                    .accessibilityIdentifier("playback.audiobook.finish")
            }
            additionalControls
            quickSavedPlaces
        }
        .listStyle(.plain)
        .focusSection()
    }

    @ViewBuilder
    private var quickSavedPlaces: some View {
        if isJellyfinAudiobook, !session.isLoading, session.request.savedPlacesKey != nil {
            let confirmed = addedBookmarkPosition.map { abs(position - Double($0) / 1_000) < 3 } ?? false
            Button {
                addedBookmarkPosition = AudiobookSavedPlacesStore.production.addBookmark(
                    atSourceTime: session.navigationPosition, for: session.request
                )
            } label: {
                HStack {
                    Label("Add Bookmark", systemImage: confirmed ? "bookmark.fill" : "bookmark")
                    if confirmed {
                        Spacer()
                        Text("Added")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityLabel("Add Bookmark")
            .accessibilityValue(confirmed ? Text("Added") : Text(""))
            .accessibilityIdentifier("playback.audio.bookmark.add-now-playing")

            Button("Add note", systemImage: "square.and.pencil") {
                guard noteDraft == nil else { return }
                session.pauseForNavigation()
                let position = AudiobookSavedPlacesStore.positionMilliseconds(fromSourceTime: session.navigationPosition)
                noteDraft = AudiobookNoteDraft(position: position)
            }
            .accessibilityIdentifier("playback.audio.note.add-now-playing")
        }
    }

    @ViewBuilder
    private var audiobookStopRejection: some View {
        if audiobookFileStopRejected {
            Text("Jellyfin couldn’t confirm that the previous audiobook file stopped.")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("playback.audiobook.next.stop-rejected")
        }
    }
    #endif

    private func chapterControls(_ chapter: PlaybackChapter) -> some View {
        HStack(spacing: 14) {
            previousChapterButton
            chapterLabel(chapter)
            nextChapterButton
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
    }

    private var previousChapterButton: some View {
        Button("Previous chapter", systemImage: "backward.end") {
            Task { await session.skipAudioChapter(forward: false) }
        }
        .accessibilityIdentifier("playback.audio.chapter.previous")
    }

    private var nextChapterButton: some View {
        Button("Next chapter", systemImage: "forward.end") {
            if session.hasNextAudioChapter {
                Task { await session.skipAudioChapter(forward: true) }
            } else {
                nextAudioItem()
            }
        }
        .disabled(!session.hasNextAudioChapter && !hasNextAudioItem && !canEndCurrentFile)
        .accessibilityIdentifier("playback.audio.chapter.next")
    }

    private func chapterLabel(_ chapter: PlaybackChapter) -> some View {
        Text(chapter.title)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .accessibilityIdentifier("playback.audio.chapter.current")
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
        HStack(spacing: albumTrackControls == nil ? 22 : 8) {
            if let albumTrackControls { trackButton(.previous, controls: albumTrackControls) }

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

            if let albumTrackControls { trackButton(.next, controls: albumTrackControls) }
        }
        .labelStyle(.iconOnly)
        .controlSize(.large)
    }

    private func trackButton(_ direction: PlaybackQueue.AdjacentDirection, controls: AlbumTrackControls) -> some View {
        let previous = direction == .previous
        let title: LocalizedStringKey = previous ? "Previous Track" : "Next Track"
        return Button(title, systemImage: previous ? "backward.end.fill" : "forward.end.fill") {
            controls.step(direction)
        }
        .buttonStyle(.glass)
        .disabled(controls.isPending)
        .accessibilityIdentifier(previous ? "playback.music.previous" : "playback.music.next")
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
}

struct AlbumRepeatButton: View {
    @Binding var mode: PlaybackQueue.AlbumRepeatMode

    var body: some View {
        let value: LocalizedStringKey
        let image: String
        switch mode {
        case .off: (value, image) = ("Off", "repeat")
        case .all: (value, image) = ("All", "repeat.circle.fill")
        case .one: (value, image) = ("One", "repeat.1")
        }
        return Button("Repeat", systemImage: image) { mode = mode.next }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .accessibilityValue(Text(value))
            .accessibilityIdentifier("playback.music.repeat")
    }
}

struct AudioPlaybackCover: View {
    let request: PlaybackRequest
    let size: CGFloat
    let usesBookPlaceholder: Bool
    @State private var cover: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24).fill(.regularMaterial)
            if let cover {
                Image(cover, scale: 1, label: Text("Cover Art"))
                    .resizable()
                    .scaledToFit()
                    .accessibilityIdentifier("playback.audio.cover")
            } else {
                Image(systemName: usesBookPlaceholder ? "book.closed" : "music.note")
                    .font(.system(size: size / 4, weight: .regular))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .task { await loadArtwork() }
    }

    private func loadArtwork() async {
        let artworkURL = request.audiobookArtworkURL ?? request.nextUpArtworkURL
        if let data = await AudiobookArtwork.data(at: artworkURL),
           let image = AudiobookArtwork.image(from: data), !Task.isCancelled {
            cover = image
        } else if let data = await AudiobookArtwork.embedded(in: request.localURL),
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

struct MusicPlaybackTimeSyncView: View {
    private enum Action {
        case read
        case publish(MusicPlaybackTimeDisplay)
    }

    private struct Scope {
        let context: MoonbaseFeatureContext
        let revision: UUID
    }

    let accounts: Accounts
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(MusicPlaybackTimePreferences.storageKey) private var data = Data()
    @AppStorage(MusicPlaybackTimePreferences.syncStorageKey) private var syncData = Data()
    @State private var scope: Scope
    @State private var available: Bool?
    @State private var probe = UUID()
    @State private var work: Task<Void, Never>?
    @State private var pendingMode = MusicPlaybackTimeDisplay.totalDuration
    @State private var confirmsPublish = false
    @State private var status: LocalizedStringResource?
    @State private var error: String?

    init(accounts: Accounts, context: MoonbaseFeatureContext) {
        self.accounts = accounts
        _scope = State(initialValue: Scope(context: context, revision: accounts.activeProfileRevision))
    }

    private var isCurrent: Bool {
        !kidsModePolicy.enabled && !accounts.kidsMode.isEnabled && scenePhase == .active
            && accounts.activeProfileRevision == scope.revision
            && accounts.featureMoonbaseContext(for: accounts.active) == scope.context
    }

    private var accountID: String { scope.context.session.accountID }
    private var preferences: MusicPlaybackTimePreferences { .init(data: data, syncData: syncData) }
    private var client: MoonbaseHomeSettingsClient {
        .init(server: MediaServer(session: scope.context.session), companion: scope.context.companion)
    }

    private var enabled: Binding<Bool> {
        Binding {
            preferences.syncEnabled(for: scope.context)
        } set: { enabled in
            guard isCurrent, available == true else { return }
            var preferences = preferences
            preferences.setSyncEnabled(enabled, for: scope.context)
            syncData = preferences.syncData
            status = nil
            if !enabled { work?.cancel() }
        }
    }

    var body: some View {
        Form {
            Section {
                MusicPlaybackTimePicker(accounts: accounts, accountID: accountID)
                    .disabled(!isCurrent || work != nil)
            }
            if available == true, isCurrent {
                syncControls
            } else {
                Section {
                    if available == nil && isCurrent {
                        ProgressView("Checking Moonbase…")
                    } else {
                        Text("Music Playback Time Sync Unavailable").foregroundStyle(.secondary)
                        if isCurrent {
                            Button("Check Again") { probe = UUID() }
                        }
                    }
                }
            }
        }
        .navigationTitle("Music Playback Time Sync")
        .task(id: isCurrent ? probe : nil) {
            guard isCurrent else { return }
            available = nil
            let supported = (try? await client.supportsSettingsSync()) == true
            guard !Task.isCancelled, isCurrent else { return }
            available = supported
        }
        .onChange(of: isCurrent) { _, current in
            if !current {
                confirmsPublish = false
                work?.cancel()
            }
        }
        .onDisappear { work?.cancel() }
        .alert("Publish Music Playback Time?", isPresented: $confirmsPublish) {
            Button("Cancel", role: .cancel) {}
            Button("Publish") {
                guard preferences.mode(for: accountID) == pendingMode else { return }
                sync(.publish(pendingMode))
            }
        } message: {
            Text("Use \(Text(pendingMode.title)) for Music Playback Time on the Moonbase mobile profile.")
        }
        .alert("Couldn’t Sync Music Playback Time", isPresented: Binding(get: { error != nil },
                                                                       set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var syncControls: some View {
        Section {
            Toggle("Sync with Moonbase", isOn: enabled)
                .accessibilityIdentifier("settings.musicTime.sync.enabled")
            if enabled.wrappedValue {
                Button("Import from Moonbase", systemImage: "arrow.down") { sync(.read) }
                    .disabled(work != nil)
                    .accessibilityIdentifier("settings.musicTime.sync.import")
                Button("Publish to Moonbase", systemImage: "arrow.up") {
                    pendingMode = preferences.mode(for: accountID)
                    confirmsPublish = true
                }
                .disabled(work != nil)
                .accessibilityIdentifier("settings.musicTime.sync.publish")
                if work != nil {
                    ProgressView("Syncing Music Playback Time…")
                } else if let status {
                    Text(status).foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Import or publish Music Playback Time for your Moonbase mobile profile.")
        }
    }

    private func sync(_ action: Action) {
        guard work == nil, isCurrent, available == true, enabled.wrappedValue else { return }
        let starting = preferences.mode(for: accountID)
        let canSync = {
            isCurrent && available == true && enabled.wrappedValue && preferences.mode(for: accountID) == starting
        }
        status = nil
        work = Task {
            defer { work = nil }
            do {
                switch action {
                case .read:
                    let incoming = try await client.readMusicPlaybackTime(canSync: canSync)
                    guard !Task.isCancelled, canSync() else { return }
                    guard let incoming else {
                        status = "Moonbase has no Music Playback Time to import."
                        return
                    }
                    var updated = preferences
                    updated.set(incoming, for: accountID)
                    data = updated.data
                    status = "Imported from Moonbase."
                case .publish(let mode):
                    try await client.publishMusicPlaybackTime(mode, canSync: canSync)
                    guard !Task.isCancelled, canSync() else { return }
                    status = "Published to Moonbase."
                }
            } catch where !Task.isCancelled && canSync() && !(error is CancellationError) {
                self.error = error.localizedDescription
            } catch {}
        }
    }
}
#endif
