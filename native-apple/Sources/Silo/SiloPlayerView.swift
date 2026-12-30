import AVKit
import SwiftUI

enum SiloPlayerPresentation: Identifiable {
    case catalog(SiloTitle, start: Double, selectedFileID: String?, forProfile: SiloClient.ProfileIdentity? = nil,
                 seasonContext: SiloSeasonScope? = nil, trackSelection: PlaybackTrackSelection? = nil)
    case extra(SiloLocalExtra, parent: SiloTitle, profile: SiloClient.ProfileIdentity)

    var id: String {
        switch self {
        case .catalog(let title, _, _, _, _, _): title.id
        case .extra(let extra, _, _): extra.id
        }
    }

    var title: String {
        switch self {
        case .catalog(let title, _, _, _, _, _): title.title
        case .extra(let extra, _, _): extra.title
        }
    }
}

struct SiloPlaybackCover: View {
    let client: SiloClient
    let onSessionError: (any Error) -> Bool
    @State private var presentation: SiloPlayerPresentation
    @State private var occurrenceID = UUID()
    @State private var viewerSelected = false
    @State private var stillWatching = SiloStillWatchingState()

    init(client: SiloClient, presentation: SiloPlayerPresentation, onSessionError: @escaping (any Error) -> Bool) {
        self.client = client
        self.onSessionError = onSessionError
        _presentation = State(initialValue: presentation)
    }

    var body: some View {
        let playing = presentation
        SiloPlayerView(client: client, presentation: playing, occurrenceID: occurrenceID,
                       viewerSelected: viewerSelected, stillWatching: $stillWatching,
                       onSessionError: onSessionError) { next, viewerSelected in
            guard presentation.id == playing.id else { return }
            occurrenceID = UUID()
            self.viewerSelected = viewerSelected
            presentation = next
        }
        .id(playing.id)
    }
}

#if os(iOS)
struct SiloTimelineScrubHold {
    let id = UUID()
    private(set) var planID: UUID

    init?(planID: UUID, wasPlaying: Bool) {
        guard wasPlaying else { return nil }
        self.planID = planID
    }

    func canResume(id: UUID, displayedPlanID: UUID?) -> Bool {
        self.id == id && planID == displayedPlanID
    }

    mutating func adopt(_ replacement: UUID, replacing original: UUID, id: UUID) -> Bool {
        guard canResume(id: id, displayedPlanID: original) else { return false }
        planID = replacement
        return true
    }
}
#endif

@MainActor
private final class SiloLocalSeekPreparation {
    private(set) var player: AVPlayer?
    private var seekSucceeded: Bool?

    func prepare(_ plan: SiloPlaybackPlan, keeping subtitle: SiloSubtitleTrack?) async throws {
        if let subtitle {
            let candidates = plan.embeddedSubtitles.selected != nil
                ? [plan.embeddedSubtitles.sidecar].compactMap { $0 } : plan.subtitles
            guard candidates.filter({ $0.matches(subtitle) }).count == 1 else {
                throw SiloClientError.incompatibleStream
            }
        }
        let item = AVPlayerItem(url: plan.url)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        let probe = AVPlayer(playerItem: item)
        probe.isMuted = true
        defer {
            probe.pause()
            item.remove(output)
        }
        for _ in 0..<40 where item.status == .unknown {
            try await Task.sleep(for: .milliseconds(200))
        }
        guard item.status == .readyToPlay else { throw SiloClientError.playbackUnavailable }
        let start = CMTime(seconds: plan.startSeconds, preferredTimescale: 1_000)
        probe.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] succeeded in
            Task { @MainActor in self?.seekSucceeded = succeeded }
        }
        for _ in 0..<30 where seekSucceeded == nil {
            try await Task.sleep(for: .milliseconds(200))
        }
        guard seekSucceeded == true, probe.currentTime().seconds.isFinite,
              abs(probe.currentTime().seconds - plan.startSeconds) < 0.4 else {
            throw SiloClientError.playbackUnavailable
        }
        // Verify decoded video while the original AVPlayer remains attached to the screen.
        probe.playImmediately(atRate: 1)
        for _ in 0..<40 {
            try Task.checkCancellation()
            guard item.status == .readyToPlay else { throw SiloClientError.playbackUnavailable }
            let time = probe.currentTime()
            if time.isNumeric, output.hasNewPixelBuffer(forItemTime: time),
               output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil {
                player = probe
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw SiloClientError.playbackUnavailable
    }
}

#if os(iOS)
private struct SiloPlaybackChapterList: View {
    @Environment(\.dismiss) private var dismiss
    let chapters: [PlaybackChapter]
    let clock: VideoPlaybackTimelineSample?
    let preview: ((Double) async -> CGImage?)?
    let jump: (Double) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if chapters.isEmpty, let clock {
                    SiloStoryboardTimelineView(clock: clock, preview: preview, jump: jump)
                } else {
                    chapterRows
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var chapterRows: some View {
        List {
            ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                Button {
                    jump(chapter.start)
                } label: {
                    LabeledContent {
                        Text(Duration.seconds(chapter.start), format: .time(pattern: .hourMinuteSecond))
                            .monospacedDigit()
                    } label: {
                        Text(chapter.title)
                    }
                }
                .disabled(clock?.seekRange.contains(chapter.start) != true)
                .accessibilityIdentifier("silo.playback.chapter.\(index)")
            }
            if let clock {
                NavigationLink {
                    SiloStoryboardTimelineView(clock: clock, preview: preview, jump: jump)
                } label: {
                    if preview != nil {
                        Label("Seek Preview", systemImage: "photo")
                    } else {
                        Label("Playback Timeline", systemImage: "clock")
                    }
                }
                .accessibilityIdentifier("silo.playback.timeline")
            }
        }
        .navigationTitle("Chapters")
    }
}

private struct SiloStoryboardTimelineView: View {
    let clock: VideoPlaybackTimelineSample
    let preview: ((Double) async -> CGImage?)?
    let jump: (Double) -> Void
    @State private var position: Double
    @State private var thumbnail: CGImage?

    init(clock: VideoPlaybackTimelineSample, preview: ((Double) async -> CGImage?)?,
         jump: @escaping (Double) -> Void) {
        self.clock = clock
        self.preview = preview
        self.jump = jump
        _position = State(initialValue: min(clock.seekRange.upperBound, max(clock.seekRange.lowerBound, clock.position)))
    }

    var body: some View {
        List {
            if preview != nil, let thumbnail {
                Image(thumbnail, scale: 1, label: Text("Seek Preview"))
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 360)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("silo.playback.storyboard")
            }
            HStack {
                Text(Duration.seconds(position), format: .time(pattern: .hourMinuteSecond))
                    .monospacedDigit()
                Spacer()
                Text(Duration.seconds(clock.duration), format: .time(pattern: .hourMinuteSecond))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: $position, in: clock.seekRange) { Text("Playback Position") }
                .accessibilityValue(MusicPlaybackTimeDisplay.duration(position))
                .accessibilityIdentifier("silo.playback.storyboard.position")
            Button("Jump to Position", systemImage: "location") {
                jump(position)
            }
            .accessibilityIdentifier("silo.playback.storyboard.jump")
        }
        .navigationTitle("Playback Timeline")
        .task(id: preview == nil ? nil : position) {
            guard let preview else {
                thumbnail = nil
                return
            }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            let image = await preview(position)
            guard !Task.isCancelled else { return }
            thumbnail = image
        }
    }
}
#endif

#if os(tvOS)
private struct SiloTVPlaybackChapterList: View {
    let chapters: [PlaybackChapter]
    let clock: VideoPlaybackTimelineSample
    let cancel: () -> Void
    let jump: (Double) -> Void
    @FocusState private var focusedChapter: Int?

    private var currentChapter: Int? {
        chapters.lastIndex { $0.start <= clock.position } ?? chapters.indices.first
    }

    private var initialFocus: Int? {
        if let currentChapter, clock.seekRange.contains(chapters[currentChapter].start) { return currentChapter }
        return chapters.firstIndex { clock.seekRange.contains($0.start) }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                List {
                    ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                        Button { jump(chapter.start) } label: {
                            HStack {
                                Text(chapter.title)
                                if currentChapter == index {
                                    Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                                }
                                Spacer()
                                Text(Duration.seconds(chapter.start), format: .time(pattern: .hourMinuteSecond))
                                    .monospacedDigit()
                            }
                        }
                        .disabled(!clock.seekRange.contains(chapter.start))
                        .accessibilityAddTraits(currentChapter == index ? .isSelected : [])
                        .accessibilityIdentifier("silo.playback.chapter.\(index)")
                        .focused($focusedChapter, equals: index)
                        .id(index)
                    }
                }
                .defaultFocus($focusedChapter, initialFocus)
                .task {
                    guard let initialFocus else { return }
                    scroll.scrollTo(initialFocus, anchor: .center)
                    await Task.yield()
                    if !Task.isCancelled { focusedChapter = initialFocus }
                }
            }
            .navigationTitle("Chapters")
        }
        .onExitCommand(perform: cancel)
    }
}
#endif

private struct SiloPlayerView: View {
    private struct ChapterSelection: Identifiable {
        let id: UUID
        let chapters: [PlaybackChapter]
        let clock: VideoPlaybackTimelineSample?
    }

    #if os(iOS)
    private struct CastSelection: Identifiable {
        let owner: GoogleCastCoordinator.Selection
        let profile: SiloClient.ProfileIdentity
        let fileID: String
        let occurrence: UUID
        var id: GoogleCastCoordinator.Selection { owner }
    }
    #endif

    private struct RemoteSubtitlePresentation: Identifiable {
        let playback: SiloPlaybackSession
        let plan: SiloPlaybackPlan
        var id: UUID { plan.subtitleRevision }
    }

    private struct CreditNextUpRequest: Equatable {
        let marker: SiloPlaybackMarker
        let planID: UUID
        let episode: SiloEpisodeBrowserRequest
    }

    private struct EpisodePreview {
        let id: UUID
        let request: SiloEpisodeBrowserRequest
        let planID: UUID
        let display: PlaybackNextUpDisplay
        let lookup: Task<SiloQueuedEpisode?, Never>
        var next: SiloQueuedEpisode?
    }

    private struct FinishedEpisode {
        let request: SiloEpisodeBrowserRequest
        let planID: UUID
        let playerSeconds: Double
        let timeout: PlaybackNextUpTimeout
        var next: SiloQueuedEpisode?
        var isAdvancing = false
    }

    private struct NextUpCountdown: Equatable {
        let planID: UUID
        let request: SiloEpisodeBrowserRequest
        let nextEpisodeID: String
        let timeout: PlaybackNextUpTimeout
        let autoplay: Bool
    }

    private struct PendingEpisodeAdvance {
        let handoff: SiloStillWatchingState.Handoff
        let next: SiloQueuedEpisode
        let playerSeconds: Double
        let keepsFrame: Bool
    }

    let client: SiloClient
    let presentation: SiloPlayerPresentation
    let occurrenceID: UUID
    let viewerSelected: Bool
    @Binding var stillWatching: SiloStillWatchingState
    let onSessionError: (any Error) -> Bool
    let onAdvance: (SiloPlayerPresentation, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @FocusState private var playerKeyboardFocused: Bool
    @State private var actionChrome = PlaybackChromeVisibility()
    @State private var transportStatus: AVPlayer.TimeControlStatus = .paused
    @State private var isTimelineDragging = false
    @State private var timelineScrub: (intent: SiloTimelineScrubHold, item: AVPlayerItem, isHolding: Bool)?
    @State private var fullStoryboardFrame: VideoTimelineFullStoryboardFrame?
    @AppStorage(VideoPlaybackTimePreferences.storageKey) private var videoTimelinePreferences = Data()
    @State private var castChooser: CastSelection?
    @State private var casting: CastSelection?
    #endif
    @State private var chapterChoices: (planID: UUID, chapters: [PlaybackChapter])?
    @State private var chapterSelection: ChapterSelection?
    @State private var localSeekError: String?
    @AppStorage(CaptionAppearance.storageKey) private var captionAppearanceData = Data()
    @Environment(Accounts.self) private var accounts: Accounts?
    @State private var automationScope: String?
    @AppStorage(PlaybackMarkerPreferences.storageKey) private var markerActions = PlaybackMarkerPreferences.defaultValue
    @AppStorage(SiloCreditSkip.replaceWithNextUpKey) private var replaceCreditsWithNextUp = false
    @State private var advanceOperation: Task<Void, Never>?
    @State private var finishedEpisode: FinishedEpisode?
    @State private var pendingEpisodeAdvance: PendingEpisodeAdvance?
    @State private var episodePreview: EpisodePreview?
    @State private var previewDismissed = false
    @State private var previewObserver: Any?
    @State private var lastObservedPlayerSeconds: Double?
    @State private var nextUpSecondsRemaining = 0
    @State private var showEpisodes = false
    @State private var player = AVPlayer()
    @State private var videoSpeed = PlaybackVideoSpeed.normal
    @State private var videoSpeedOptions: [PlaybackVideoSpeed] = []
    @State private var speedDurationObservation: NSKeyValueObservation?
    @State private var defaultSpeedObservation: NSKeyValueObservation?
    @State private var playback: SiloPlaybackSession?
    @State private var activePlan: SiloPlaybackPlan?
    @State private var quality = SiloPlaybackQuality.automatic
    @State private var qualityOperation: Task<Void, Never>?
    @State private var localReanchorOperation: Task<Void, Never>?
    @State private var qualityError: String?
    @State private var audioChoices: (fileID: String, tracks: [SiloAudioTrack])?
    @State private var audioOperation: Task<Void, Never>?
    @State private var audioError: String?
    @State private var subtitle: SiloSubtitleTrack?
    @State private var subtitleOperation: Task<Void, Never>?
    @State private var subtitleChange: Task<Void, Never>?
    @State private var subtitleError: String?
    @State private var subtitleCues: PlaybackSubtitleCues?
    @State private var primarySubtitleDelayMilliseconds = 0
    #if os(iOS)
    @State private var showsPrimarySubtitleDelay = false
    #endif
    @State private var remoteSubtitles: RemoteSubtitlePresentation?
    @State private var remoteSubtitleRefresh: Task<Bool, Error>?
    @State private var credentialRenewal: Task<Void, Never>?
    @State private var itemObservation: NSKeyValueObservation?
    @State private var pauseObservation: NSKeyValueObservation?
    @State private var timeObserver: Any?
    @State private var markerObserver: Any?
    @State private var markerResponse: (fileID: String, value: SiloMarkerResponse)?
    @State private var markerState = SiloMarkerPlaybackState()
    @State private var markerPrompt: SiloPlaybackMarker?
    @State private var markerSeek: Task<Void, Never>?
    @State private var isSeekingPastCredits = false
    @State private var endedDuringCreditSeek = false
    @State private var creditNextUp: (request: CreditNextUpRequest, next: SiloQueuedEpisode)?
    @State private var errorMessage: String?
    @State private var isPreparing = true
    @State private var hasPlayed = false
    @State private var didClose = false

    private var episodeBrowserRequest: SiloEpisodeBrowserRequest? {
        guard case .catalog(let title, _, _, let profile?, let context, _) = presentation else { return nil }
        return SiloEpisodeBrowserRequest(current: title, seasonContext: context, profile: profile)
    }

    private var watchingOccurrence: SiloStillWatchingState.Occurrence? {
        guard let request = episodeBrowserRequest else { return nil }
        return .init(id: occurrenceID, episodeID: request.currentID, profile: request.profile)
    }

    private var markerPlanID: UUID? {
        let preferences = PlaybackMarkerPreferences(raw: markerActions)
        guard case .catalog(let title, _, _, _, _, _) = presentation,
              title.kind == .movie || title.kind == .episode,
              PlaybackMarkerKind.siloKinds.contains(where: { preferences[$0] != .disabled }) else { return nil }
        return activePlan?.subtitleRevision
    }

    private var creditNextUpRequest: CreditNextUpRequest? {
        guard replaceCreditsWithNextUp, let marker = markerPrompt, marker.kind == .credits, let plan = activePlan,
              let duration = player.currentItem?.duration.seconds, let episode = episodeBrowserRequest,
              SiloCreditSkip(marker: marker, offset: plan.timelineOffset, playerDuration: duration).isTerminal else { return nil }
        return CreditNextUpRequest(marker: marker, planID: plan.subtitleRevision, episode: episode)
    }

    private var isHoldingFrame: Bool {
        finishedEpisode != nil || pendingEpisodeAdvance != nil
    }

    private var offersVideoSpeed: Bool {
        !didClose && !isHoldingFrame && !isPreparing && errorMessage == nil && qualityOperation == nil
            && audioOperation == nil && subtitleChange == nil && videoSpeedOptions.count > 1
    }

    #if os(iOS)
    private var canAdjustPrimarySubtitleDelay: Bool {
        guard !didClose, !isHoldingFrame, !isPreparing, !isChangingPlaybackPlan, errorMessage == nil,
              subtitle != nil, let subtitleCues, !subtitleCues.isEmpty, let activePlan else { return false }
        return activePlan.embeddedSubtitles.burnedSubtitleID == nil
    }

    private var keepsPlayerActionsVisible: Bool {
        voiceOverEnabled || isPreparing || isHoldingFrame || isChangingPlaybackPlan || errorMessage != nil
            || showEpisodes || chapterSelection != nil || remoteSubtitles != nil || showsPrimarySubtitleDelay
            || qualityError != nil || audioError != nil || subtitleError != nil || localSeekError != nil
    }

    private var showsPlayerActions: Bool { keepsPlayerActionsVisible || actionChrome.isVisible }

    private var acceptsSpeedKeys: Bool {
        offersVideoSpeed && !voiceOverEnabled && !showEpisodes && chapterSelection == nil
            && remoteSubtitles == nil && !showsPrimarySubtitleDelay
            && qualityError == nil && audioError == nil && subtitleError == nil && localSeekError == nil
    }

    private var offersChromecast: Bool {
        guard GoogleCastCoordinator.shared != nil, !didClose, !isPreparing, !isChangingPlaybackPlan,
              !isHoldingFrame, errorMessage == nil, playback != nil, activePlan != nil,
              !player.isExternalPlaybackActive, accounts?.kidsMode.isEnabled != true,
              case .catalog(let title, _, _, _, _, _) = presentation else { return false }
        return title.kind == .movie || title.kind == .episode
    }

    private var castReceiver: GoogleCastReceiver? {
        guard let casting, holdsCastSelection(casting) else { return nil }
        return GoogleCastCoordinator.shared?.receiver(for: casting.owner)
    }

    private func holdsCastSelection(_ selection: CastSelection) -> Bool {
        selection.occurrence == occurrenceID && selection.owner.itemID == presentation.id
            && (castChooser?.id == selection.id || casting?.id == selection.id)
            && accounts?.kidsMode.isEnabled != true
    }

    private func selectChromecast() {
        if let casting, castReceiver != nil {
            castChooser = casting
            return
        }
        guard offersChromecast, let playback, let plan = activePlan else { return }
        Task {
            let profile = await playback.receiverProfile()
            guard await playback.authorizesReceiverPlayback(), offersChromecast,
                  activePlan?.subtitleRevision == plan.subtitleRevision, castChooser == nil else { return }
            let owner = GoogleCastCoordinator.Selection(accountID: client.baseURL.absoluteString + "#" + profile.id,
                                                        itemID: presentation.id, revision: profile.selection)
            castChooser = CastSelection(owner: owner, profile: profile, fileID: plan.fileID, occurrence: occurrenceID)
        }
    }

    private func startCast(_ receiver: GoogleCastReceiver, selection: CastSelection,
                           controller: GoogleCastCoordinator) async {
        guard offersChromecast, holdsCastSelection(selection), let playback, let plan = activePlan,
              plan.fileID == selection.fileID, case .catalog(let title, _, _, _, _, _) = presentation else { return }
        let playerSeconds = player.currentTime().seconds
        guard playerSeconds.isFinite else { return }
        let started = await controller.startSilo(receiver, client: client, profile: selection.profile,
                                                 title: title, fileID: selection.fileID,
                                                 sourceSeconds: plan.sourcePosition(playerSeconds), owner: selection.owner,
                                                 isCurrent: { holdsCastSelection(selection) }) {
            guard holdsCastSelection(selection), self.playback === playback,
                  activePlan?.subtitleRevision == plan.subtitleRevision,
                  let stop = close(requireConfirmedStop: true) else { throw CancellationError() }
            do {
                try await stop.value
            } catch where !Task.isCancelled {
                throw PlaybackFailure("Silo couldn’t finish playback on this device. Open the title again to play here.")
            }
        }
        if started { casting = selection }
    }
    #endif

    var body: some View {
        let localPlayer = ZStack {
            Color.black.ignoresSafeArea()
            videoSurface
                .ignoresSafeArea()
                .accessibilityIdentifier("silo.playback")
                .allowsHitTesting(!isHoldingFrame)
                .accessibilityHidden(isHoldingFrame)
            if finishedEpisode?.isAdvancing == true {
                ProgressView("Opening Next Episode…")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if isPreparing || qualityOperation != nil || audioOperation != nil {
                ProgressView("Preparing \(presentation.title)…")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if subtitleChange != nil || (subtitleOperation != nil && activePlan?.embeddedSubtitles.sidecar != nil) {
                ProgressView("Loading Subtitle…")
                    .tint(.white)
                    .foregroundStyle(.white)
                    .allowsHitTesting(false)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .padding()
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
        }
        .overlay(alignment: .bottom) {
            if let subtitleCues, let activePlan, !isPreparing {
                let appearance = CaptionAppearance(data: captionAppearanceData)
                GeometryReader { geometry in
                    TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                        let playerSeconds = player.currentTime().seconds
                        if let text = activePlan.subtitleText(subtitleCues, playerSeconds: playerSeconds,
                                                              delayMilliseconds: primarySubtitleDelayMilliseconds) {
                            NativeCaptionText(text: text, appearance: appearance)
                                .padding(.horizontal)
                                .padding(.bottom, 44 + geometry.size.height * appearance.renderedOffset)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let next = finishedEpisode?.next, finishedEpisode?.isAdvancing == false {
                nextEpisodeCard(next, display: playbackAutomation.display, isPreview: false)
            } else if finishedEpisode == nil, !didClose, !previewDismissed, !isChangingPlaybackPlan,
                      let preview = currentEpisodePreview, let next = preview.next {
                nextEpisodeCard(next, display: preview.display, isPreview: true)
            } else if let markerPrompt {
                Group {
                    if let creditNextUp, creditNextUp.request == creditNextUpRequest {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Next Up").font(.subheadline).foregroundStyle(.secondary)
                            Text(creditNextUp.next.title.title).font(.headline)
                            HStack {
                                Button("Play Next Episode", systemImage: "play.fill") {
                                    skipMarker(markerPrompt, nextEpisodeID: creditNextUp.next.title.id, viewerInitiated: true)
                                }
                                .buttonStyle(.glassProminent)
                                .accessibilityIdentifier("silo.playback.next-up")
                                Button("Keep Watching") {
                                    markerState.consume(markerPrompt)
                                    self.markerPrompt = nil
                                }
                                .buttonStyle(.glass)
                            }
                        }
                        .padding()
                        .background(.regularMaterial, in: .rect(cornerRadius: 18))
                    } else {
                        Button(markerPrompt.kind.skipTitle, systemImage: "forward.end.fill") {
                            skipMarker(markerPrompt, viewerInitiated: true)
                        }
                            .buttonStyle(.glassProminent)
                            .accessibilityIdentifier("silo.playback.skip-marker")
                    }
                }
                .padding(.trailing)
                .padding(.bottom, 68)
            }
        }
        .overlay(alignment: .topLeading) {
            HStack {
                if episodeBrowserRequest != nil, playback != nil {
                    Button("Episodes", systemImage: "list.bullet.rectangle") { showEpisodes = true }
                        .accessibilityIdentifier("silo.playback.episodes")
                }
                #if os(iOS)
                chapterControl
                #endif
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
                    .accessibilityIdentifier("silo.playback.quality")
                }
                if let activePlan, activePlan.supportsServerAudioSelection, let audioChoices,
                   audioChoices.fileID == activePlan.fileID, audioChoices.tracks.count > 1 {
                    Menu("Audio Track", systemImage: "waveform") {
                        ForEach(audioChoices.tracks) { track in
                            Button {
                                changeAudio(track, for: activePlan)
                            } label: {
                                if activePlan.selectedAudioID == track.id { Label(track.title, systemImage: "checkmark") }
                                else { Text(track.title) }
                            }
                        }
                    }
                    .accessibilityIdentifier("silo.playback.audio")
                }
                if let activePlan, let playback, !activePlan.subtitles.isEmpty || activePlan.canChangeQuality {
                    Menu("Subtitles", systemImage: "captions.bubble") {
                        Button {
                            chooseLocalSubtitle(nil, for: activePlan)
                        } label: {
                            if subtitle == nil, activePlan.embeddedSubtitles.selected == nil {
                                Label("Off", systemImage: "checkmark")
                            } else {
                                Text("Off")
                            }
                        }
                        ForEach(activePlan.subtitles) { track in
                            Button {
                                chooseLocalSubtitle(track, for: activePlan)
                            } label: {
                                if subtitle == track { Label(track.title, systemImage: "checkmark") }
                                else { Text(track.title) }
                            }
                        }
                        if activePlan.canChangeQuality {
                            ForEach(activePlan.embeddedSubtitles.choices) { track in
                                Button {
                                    changeEmbeddedSubtitle(track, for: activePlan)
                                } label: {
                                    if activePlan.embeddedSubtitles.selected == track { Label(track.title, systemImage: "checkmark") }
                                    else { Text(track.title) }
                                }
                            }
                            Button("Download Subtitles", systemImage: "arrow.down.circle") {
                                remoteSubtitles = RemoteSubtitlePresentation(playback: playback, plan: activePlan)
                            }
                        }
                        #if os(iOS)
                        if canAdjustPrimarySubtitleDelay {
                            Button("Subtitle Delay", systemImage: "timer") {
                                showsPrimarySubtitleDelay = true
                            }
                            .accessibilityIdentifier("silo.playback.subtitleDelay.open")
                        }
                        #endif
                    }
                    .accessibilityIdentifier("silo.playback.subtitles")
                }
            }
            .buttonStyle(.glass)
            .labelStyle(.iconOnly)
            .disabled(isHoldingFrame || isPreparing || isChangingPlaybackPlan || markerSeek != nil || errorMessage != nil)
            .padding()
            #if os(iOS)
            .playbackChromeVisibility(showsPlayerActions && !showsPrimarySubtitleDelay)
            .simultaneousGesture(TapGesture().onEnded { actionChrome.reveal() })
            #endif
        }
        .sheet(isPresented: $showEpisodes) {
            if let request = episodeBrowserRequest {
                SiloEpisodeBrowserView(client: client, request: request, onSessionError: onSessionError) { pick in
                    guard !didClose else { return }
                    clearEpisodePreview()
                    stopThenAdvance(forProfile: request.profile, viewerSelected: true) {
                        .catalog(pick.title, start: pick.title.positionSeconds ?? 0, selectedFileID: nil,
                                 forProfile: request.profile, seasonContext: pick.scope)
                    }
                }
            }
        }
        .sheet(item: $remoteSubtitles) { presentation in
            RemoteSubtitleDownloadView(
                searchProvider: { language in
                    try await withPlaybackSession {
                        try await presentation.playback.searchRemoteSubtitles(language: language, for: presentation.plan)
                    }
                },
                download: { choice in
                    try await withPlaybackSession {
                        try await presentation.playback.downloadRemoteSubtitle(choice, for: presentation.plan)
                    }
                },
                isCurrent: { !didClose && activePlan?.subtitleRevision == presentation.id },
                activate: { saved in
                    try await withPlaybackSession { try await applyRemoteSubtitle(saved, presentation: presentation) }
                }
            )
        }
        .alert("Couldn’t Load Subtitle", isPresented: Binding(
            get: { subtitleError != nil },
            set: { if !$0 { subtitleError = nil } }
        )) {
            Button("OK", role: .cancel) { subtitleError = nil }
        } message: {
            Text(subtitleError ?? "")
        }
        .alert("Couldn’t Change Video Quality", isPresented: Binding(
            get: { qualityError != nil },
            set: { if !$0 { qualityError = nil } }
        )) {
            Button("OK", role: .cancel) { qualityError = nil }
        } message: {
            Text(qualityError ?? "")
        }
        .alert("Couldn’t Change Audio Track", isPresented: Binding(
            get: { audioError != nil },
            set: { if !$0 { audioError = nil } }
        )) {
            Button("OK", role: .cancel) { audioError = nil }
        } message: {
            Text(audioError ?? "")
        }
        .overlay(alignment: .topTrailing) {
            HStack {
                #if os(iOS)
                if offersVideoSpeed {
                    PlaybackVideoSpeedMenu(options: videoSpeedOptions, speed: videoSpeed, onSelect: selectVideoSpeed)
                        .accessibilityIdentifier("silo.playback.speed")
                }
                if offersChromecast {
                    Button("Chromecast", systemImage: "tv", action: selectChromecast)
                        .buttonStyle(.glass)
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("silo.playback.googleCast")
                }
                #endif
                Button("Close Player", systemImage: "xmark") {
                    advanceOperation?.cancel()
                    close()
                    dismiss()
                }
                .buttonStyle(.glass)
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("silo.playback.close")
            }
            .padding()
            #if os(iOS)
            .playbackChromeVisibility(showsPlayerActions && !showsPrimarySubtitleDelay)
            .simultaneousGesture(TapGesture().onEnded { actionChrome.reveal() })
            #endif
        }
        .task(id: activePlan?.subtitleRevision) { await loadChapterChoices() }
        .onChange(of: activePlan?.subtitleRevision) { _, _ in chapterSelection = nil }
        .alert("Couldn’t Seek", isPresented: Binding(
            get: { localSeekError != nil },
            set: { if !$0 { localSeekError = nil } }
        )) {
            Button("OK", role: .cancel) { localSeekError = nil }
        } message: {
            Text(localSeekError ?? "")
        }
        #if os(iOS)
        .overlay { videoTimelineOverlay }
        .overlay(alignment: .top) { primarySubtitleDelayPanel }
        .sheet(item: $chapterSelection) { selection in
            let preview: ((Double) async -> CGImage?)? = storyboardPreviewsEnabled ? { position in
                await storyboardPreview(at: position, planID: selection.id) { chapterSelection?.id == selection.id }
            } : nil
            SiloPlaybackChapterList(chapters: selection.chapters, clock: selection.clock, preview: preview) { position in
                chapterSelection = nil
                Task { await seekInVideoTimeline(position, for: selection.id) }
            }
        }
        .onChange(of: activePlan?.subtitleRevision) { _, current in
            if let timelineScrub, timelineScrub.intent.planID != current { self.timelineScrub = nil }
            if let fullStoryboardFrame, fullStoryboardFrame.scope != current { self.fullStoryboardFrame = nil }
        }
        .onChange(of: canAdjustPrimarySubtitleDelay) { _, available in
            if !available { showsPrimarySubtitleDelay = false }
        }
        .playbackChromeAutoHide($actionChrome, while: !keepsPlayerActionsVisible && !isTimelineDragging && transportStatus == .playing)
        .onChange(of: keepsPlayerActionsVisible) { _, _ in actionChrome.reveal() }
        .focusable(interactions: .edit)
        .focused($playerKeyboardFocused)
        .focusEffectDisabled()
        .task(id: acceptsSpeedKeys) {
            guard acceptsSpeedKeys else {
                playerKeyboardFocused = false
                return
            }
            await Task.yield()
            if !Task.isCancelled { playerKeyboardFocused = true }
        }
        .onKeyPress(phases: [.down, .repeat]) { key in
            guard acceptsSpeedKeys,
                  let action = PlaybackKeyboardAction.action(for: key.key, modifiers: key.modifiers),
                  action == .slower || action == .faster,
                  let speed = PlaybackVideoSpeed.step(from: videoSpeed.rawValue, by: action == .slower ? -1 : 1,
                                                       options: videoSpeedOptions) else { return .ignored }
            selectVideoSpeed(speed)
            return .handled
        }
        #endif
        #if os(tvOS)
        .modifier(TVPlaybackIdleHandling(player: player))
        .sheet(item: $chapterSelection) { selection in
            if let clock = selection.clock {
                SiloTVPlaybackChapterList(
                    chapters: selection.chapters, clock: clock, cancel: { chapterSelection = nil }
                ) { position in
                    chapterSelection = nil
                    Task { await seekInVideoTimeline(position, for: selection.id) }
                }
            }
        }
        #endif
        #if os(iOS)
        let presentation = ZStack {
            if let receiver = castReceiver {
                GoogleCastPlaybackCover(receiver: receiver, title: self.presentation.title, showControls: selectChromecast)
            } else {
                localPlayer
            }
        }
        .sheet(item: $castChooser, onDismiss: {
            if didClose, casting == nil { dismiss() }
        }) { selection in
            if let controller = GoogleCastCoordinator.shared {
                GoogleCastControls(controller: controller, owner: selection.owner,
                                   isCurrent: { holdsCastSelection(selection) }, canConnect: { !didClose }) { receiver in
                    await startCast(receiver, selection: selection, controller: controller)
                }
            }
        }
        .task(id: casting?.id) {
            guard let casting, let controller = GoogleCastCoordinator.shared else { return }
            await controller.observePlayback(for: casting.owner, isCurrent: { holdsCastSelection(casting) })
            if !Task.isCancelled, self.casting?.id == casting.id {
                self.casting = nil
                castChooser = nil
                dismiss()
            }
        }
        #else
        let presentation = localPlayer
        #endif
        return presentation.task { await open() }
        .task(id: activePlan?.subtitleRevision) { await loadAudioChoices() }
        .task(id: markerPlanID) { await loadMarkers() }
        .task(id: creditNextUpRequest) { await loadCreditNextUp() }
        .task(id: nextUpCountdown) { await countDownToNextEpisode() }
        .alert("Still Watching?", isPresented: Binding(get: { pendingEpisodeAdvance != nil }, set: { _ in })) {
            Button("Continue") { resolveStillWatching(continueWatching: true) }
            Button("Done", role: .cancel) { resolveStillWatching(continueWatching: false) }
        }
        .onDisappear {
            #if os(iOS)
            if let casting, let controller = GoogleCastCoordinator.shared {
                Task { await controller.command(.stop, owner: casting.owner, isCurrent: { true }) }
            }
            #endif
            advanceOperation?.cancel()
            clearEpisodePreview()
            close()
            if finishedEpisode?.isAdvancing == true { player.replaceCurrentItem(with: nil) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem, !didClose else { return }
            if isSeekingPastCredits { endedDuringCreditSeek = true }
            else { finishEpisode() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemTimeJumped)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem, !didClose, markerSeek == nil else { return }
            markerState.recordTimeJump()
            if hasPlayed, !isPreparing, !isChangingPlaybackPlan, finishedEpisode == nil,
               pendingEpisodeAdvance == nil, let occurrence = watchingOccurrence,
               let previous = lastObservedPlayerSeconds, abs(player.currentTime().seconds - previous) >= 1 {
                stillWatching.noteActivity(in: occurrence)
            }
            updateEpisodePreview()
        }
    }

    private func nextEpisodeCard(_ next: SiloQueuedEpisode, display: PlaybackNextUpDisplay, isPreview: Bool) -> some View {
        let compact = display == .minimal
        let actions = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading))
            : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: 10) {
            Text("Next Up").font(.subheadline).foregroundStyle(.secondary)
            if !compact, let season = next.title.seasonNumber, let episode = next.title.episodeNumber {
                Text("S\(season) · E\(episode)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Season \(season), Episode \(episode)"))
                    .accessibilityIdentifier("silo.playback.next-up.episode-number")
            }
            Text(next.title.title)
                .font(compact ? .subheadline : .headline)
                .lineLimit(compact && !dynamicTypeSize.isAccessibilitySize ? 1 : 3)
                .accessibilityAddTraits(.isHeader)
            if let countdown = nextUpCountdown {
                let total = countdown.timeout.seconds
                let remaining = nextUpSecondsRemaining > 0 ? min(nextUpSecondsRemaining, total) : total
                let interval = Duration.seconds(remaining).formatted(.units(allowed: [.seconds], width: .wide))
                let label: LocalizedStringKey = countdown.autoplay ? "Playing in \(interval)" : "Closing in \(interval)"
                ProgressView(value: Double(remaining), total: Double(total)) {
                    Text(label).font(.caption).monospacedDigit()
                }
                .accessibilityIdentifier("silo.playback.natural-next-up.countdown")
            }
            actions {
                Button("Play Next", systemImage: "play.fill") {
                    if isPreview { playPreviewSuccessor() }
                    else { playFinishedEpisodeSuccessor() }
                }
                .buttonStyle(.glassProminent)
                .accessibilityLabel(Text("Play Next, \(next.title.title)"))
                .accessibilityIdentifier(isPreview ? "silo.playback.preview-next-up.play" : "silo.playback.natural-next-up.play")
                if isPreview {
                    Button("Dismiss Next Up", systemImage: "xmark") { previewDismissed = true }
                        .buttonStyle(.glass)
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("silo.playback.preview-next-up.dismiss")
                } else {
                    Button("Done") {
                        close()
                        dismiss()
                    }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("silo.playback.natural-next-up.done")
                }
            }
        }
        .padding(compact ? 12 : 16)
        .frame(maxWidth: compact && !dynamicTypeSize.isAccessibilitySize ? 244 : 320, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .contain)
        .padding(.trailing)
        .padding(.bottom, 68)
    }

    @ViewBuilder
    private var videoSurface: some View {
        #if os(tvOS)
        TVVideoPlaybackSurface(player: player, speeds: offersVideoSpeed ? videoSpeedOptions : [],
                               selectedSpeed: videoSpeed, onSelectSpeed: selectVideoSpeed, onOpenChapters: tvChapterAction)
        #else
        VideoPlayer(player: player) {
            if storyboardPreviewsEnabled, let fullStoryboardFrame,
               fullStoryboardFrame.canPresent(on: activePlan?.subtitleRevision, whileDragging: isTimelineDragging && canUseVideoTimeline) {
                VideoTimelineFullStoryboardCover(image: fullStoryboardFrame.image) {
                    if let scrubID = fullStoryboardFrame.scrubID { holdTimelineScrub(scrubID) }
                }
            }
        }
        .simultaneousGesture(TapGesture().onEnded {
            if keepsPlayerActionsVisible { actionChrome.reveal() }
            else { actionChrome.toggle() }
        })
        #endif
    }

    #if os(tvOS)
    private var tvChapterAction: (() -> Void)? {
        guard let planID = activePlan?.subtitleRevision, tvChapterSelection(for: planID) != nil else { return nil }
        return {
            Task {
                guard let scope = automationScope, let playback, await playback.automationScope() == scope,
                      !Task.isCancelled else { return }
                chapterSelection = tvChapterSelection(for: planID)
            }
        }
    }

    private func tvChapterSelection(for planID: UUID) -> ChapterSelection? {
        guard case .catalog = presentation, automationScope != nil, canUseVideoTimeline,
              activePlan?.subtitleRevision == planID, let chapterChoices, chapterChoices.planID == planID,
              let clock = videoTimelineSample(), chapterChoices.chapters.contains(where: { clock.seekRange.contains($0.start) })
        else { return nil }
        return ChapterSelection(id: planID, chapters: chapterChoices.chapters, clock: clock)
    }
    #endif

    #if os(iOS)
    @ViewBuilder
    private var primarySubtitleDelayPanel: some View {
        if showsPrimarySubtitleDelay, canAdjustPrimarySubtitleDelay {
            SubtitleDelayPanel(milliseconds: Binding(
                get: { primarySubtitleDelayMilliseconds },
                set: { if canAdjustPrimarySubtitleDelay { primarySubtitleDelayMilliseconds = $0 } }
            ), preview: {
                guard let activePlan, let subtitleCues else { return nil }
                return activePlan.subtitlePreview(subtitleCues, playerSeconds: player.currentTime().seconds,
                                                 delayMilliseconds: primarySubtitleDelayMilliseconds)
            }) {
                showsPrimarySubtitleDelay = false
            }
            .padding(.horizontal)
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private var chapterControl: some View {
        if case .catalog = presentation, let planID = activePlan?.subtitleRevision, automationScope != nil {
            let chapters = chapterChoices.flatMap { $0.planID == planID ? $0.chapters : nil } ?? []
            let clock = videoTimelineSample()
            if !chapters.isEmpty || clock != nil {
                Button {
                    chapterSelection = ChapterSelection(id: planID, chapters: chapters, clock: videoTimelineSample())
                } label: {
                    if chapters.isEmpty {
                        Label("Playback Timeline", systemImage: "clock")
                    } else {
                        Label("Chapters", systemImage: "list.bullet")
                    }
                }
                .accessibilityIdentifier(chapters.isEmpty ? "silo.playback.timeline" : "silo.playback.chapters")
            }
        }
    }

    private var storyboardPreviewsEnabled: Bool {
        VideoPlaybackTimePreferences(data: videoTimelinePreferences).layout(for: automationScope).storyboard.mode.showsPreview
    }

    private func storyboardPreview(at position: Double, planID: UUID, isCurrent: () -> Bool) async -> CGImage? {
        guard storyboardPreviewsEnabled, !didClose, isCurrent(), let plan = activePlan, plan.subtitleRevision == planID,
              let playback else { return nil }
        let image = try? await playback.storyboardThumbnail(at: position, for: plan)
        guard !Task.isCancelled, storyboardPreviewsEnabled, !didClose, isCurrent(),
              activePlan?.subtitleRevision == planID else { return nil }
        return image
    }

    private var inlineStoryboardSource: VideoTimelineStoryboardSource? {
        guard case .catalog = presentation, let plan = activePlan else { return nil }
        let planID = plan.subtitleRevision
        return VideoTimelineStoryboardSource(scope: planID, sourceDuration: plan.sourceDuration, thumbnail: { position in
            await storyboardPreview(at: position, planID: planID) { isTimelineDragging && canUseVideoTimeline }
        }, filmstrip: { positions in
            guard storyboardPreviewsEnabled, isTimelineDragging, canUseVideoTimeline,
                  activePlan?.subtitleRevision == planID, let playback else { return [:] }
            let images = (try? await playback.storyboardFilmstrip(at: positions, for: plan)) ?? [:]
            guard !Task.isCancelled, storyboardPreviewsEnabled, isTimelineDragging, canUseVideoTimeline,
                  activePlan?.subtitleRevision == planID else { return [:] }
            return images
        })
    }

    private var videoTimelineOverlay: some View {
        VideoPlaybackTimelineOverlay(accountID: automationScope,
                                     isVisible: showsPlayerActions && canUseVideoTimeline && !showsPrimarySubtitleDelay,
                                     sample: { videoTimelineSample() }, seek: seekFromVideoTimeline,
                                     storyboard: inlineStoryboardSource, scrubActions: timelineScrubActions,
                                     fullStoryboard: $fullStoryboardFrame) { interaction in
            if case .drag(let active) = interaction { isTimelineDragging = active }
            actionChrome.reveal()
        }
    }

    private var timelineScrubActions: VideoTimelineScrubActions {
        VideoTimelineScrubActions(begin: beginTimelineScrub, previewReady: holdTimelineScrub,
                                  seek: seekTimelineScrub, cancel: { id in
            Task { await finishTimelineScrub(id) }
        })
    }

    private func beginTimelineScrub() -> UUID? {
        guard case .catalog = presentation, canUseVideoTimeline, timelineScrub == nil,
              automationScope != nil, let plan = activePlan, let item = player.currentItem,
              let intent = SiloTimelineScrubHold(planID: plan.subtitleRevision,
                                                wasPlaying: player.timeControlStatus == .playing) else { return nil }
        timelineScrub = (intent, item, false)
        return intent.id
    }

    private func holdsTimelineScrub(_ id: UUID) -> Bool {
        guard !didClose, let timelineScrub, timelineScrub.item === player.currentItem else { return false }
        return timelineScrub.intent.canResume(id: id, displayedPlanID: activePlan?.subtitleRevision)
    }

    private func holdTimelineScrub(_ id: UUID) {
        guard isTimelineDragging, canUseVideoTimeline, holdsTimelineScrub(id),
              timelineScrub?.isHolding == false, player.timeControlStatus == .playing else { return }
        timelineScrub?.isHolding = true
        player.pause()
    }

    private func seekTimelineScrub(_ id: UUID, _ position: Double) async {
        if holdsTimelineScrub(id) {
            await seekInVideoTimeline(position, for: activePlan?.subtitleRevision, scrubID: id)
        }
        await finishTimelineScrub(id)
    }

    private func finishTimelineScrub(_ id: UUID) async {
        guard timelineScrub?.intent.id == id else { return }
        defer { if timelineScrub?.intent.id == id { timelineScrub = nil } }
        guard isHoldingTimelineScrub, holdsTimelineScrub(id), !Task.isCancelled,
              let playback, let scope = automationScope, await playback.automationScope() == scope,
              !Task.isCancelled, holdsTimelineScrub(id) else { return }
        player.play()
    }

    private func seekFromVideoTimeline(_ sourceSeconds: Double) async {
        await seekInVideoTimeline(sourceSeconds, for: activePlan?.subtitleRevision)
    }

    #endif

    private func loadChapterChoices() async {
        guard case .catalog = presentation, let plan = activePlan, let playback else { return }
        let chapters = (try? await playback.chapters(for: plan)) ?? []
        guard !Task.isCancelled, !didClose, activePlan?.subtitleRevision == plan.subtitleRevision else { return }
        chapterChoices = (plan.subtitleRevision, chapters)
    }

    private var canUseVideoTimeline: Bool {
        !didClose && !isHoldingFrame && !isPreparing && !isChangingPlaybackPlan && markerSeek == nil && errorMessage == nil
    }

    private func videoTimelineSample(includingReanchor: Bool = true) -> VideoPlaybackTimelineSample? {
        guard let plan = activePlan, let item = player.currentItem, item.status == .readyToPlay else { return nil }
        let playerSeconds = player.currentTime().seconds
        if includingReanchor, let duration = plan.ordinaryReanchorDuration, duration > 0.001, playerSeconds.isFinite {
            return VideoPlaybackTimelineSample(position: min(duration, plan.sourcePosition(playerSeconds)),
                                               duration: duration, seekRange: 0...(duration - 0.001),
                                               rate: Double(videoSpeed.rawValue))
        }
        let ranges: [ClosedRange<Double>] = item.seekableTimeRanges.compactMap { value in
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = range.end.seconds
            guard start.isFinite, end.isFinite, start < end else { return nil }
            return start...end
        }
        return plan.videoTimeline(playerSeconds: playerSeconds, playerDuration: item.duration.seconds,
                                  seekableRanges: ranges, rate: Double(videoSpeed.rawValue))
    }

    private func seekInVideoTimeline(_ sourceSeconds: Double, for planID: UUID?, scrubID: UUID? = nil) async {
        guard let playback, let scope = automationScope, let plan = activePlan,
              plan.subtitleRevision == planID, let item = player.currentItem,
              await playback.automationScope() == scope,
              !Task.isCancelled, canUseVideoTimeline, activePlan?.subtitleRevision == plan.subtitleRevision,
              player.currentItem === item else { return }
        #if os(iOS)
        if let scrubID, !holdsTimelineScrub(scrubID) { return }
        #endif
        guard let clock = videoTimelineSample(includingReanchor: false),
              let position = plan.videoTimelineSeek(sourceSeconds, in: clock) else {
            if let duration = plan.ordinaryReanchorDuration, sourceSeconds.isFinite,
               sourceSeconds >= 0, sourceSeconds < duration {
                await reanchorVideo(to: sourceSeconds, for: plan, item: item, playback: playback, scrubID: scrubID)
            }
            return
        }
        let sought = await player.seek(to: CMTime(seconds: position, preferredTimescale: 1_000),
                                       toleranceBefore: .zero, toleranceAfter: .zero)
        guard sought, !Task.isCancelled, canUseVideoTimeline, activePlan?.subtitleRevision == plan.subtitleRevision,
              player.currentItem === item else { return }
        let landed = player.currentTime().seconds
        if landed.isFinite {
            await reportTimelineLanding(landed, for: plan, playback: playback, scrubID: scrubID)
        }
    }

    private func reportTimelineLanding(_ position: Double, for plan: SiloPlaybackPlan,
                                       playback: SiloPlaybackSession, scrubID: UUID?) async {
        let item = player.currentItem
        let paused = player.timeControlStatus == .paused && !isHoldingTimelineScrub
        #if os(iOS)
        // The transport should restore its local play intent before waiting on telemetry or HLS renewal.
        if let scrubID { await finishTimelineScrub(scrubID) }
        #endif
        guard !Task.isCancelled, !didClose, activePlan?.subtitleRevision == plan.subtitleRevision,
              player.currentItem === item else { return }
        await reportProgress(playback, playerSeconds: position, paused: paused)
    }

    private func reanchorVideo(to position: Double, for original: SiloPlaybackPlan, item: AVPlayerItem,
                               playback: SiloPlaybackSession, scrubID: UUID?) async {
        let preparation = SiloLocalSeekPreparation()
        let selectedSubtitle = subtitle
        let operation = Task {
            defer { localReanchorOperation = nil }
            do {
                let plan = try await playback.reanchorLocalPlayback(to: position, for: original) { candidate in
                    try await preparation.prepare(candidate, keeping: selectedSubtitle)
                }
                guard !Task.isCancelled, !didClose, activePlan?.subtitleRevision == original.subtitleRevision,
                      player.currentItem === item, let replacement = preparation.player else { return }
                let autoPlay = player.timeControlStatus != .paused
                #if os(iOS)
                if let scrubID, var scrub = timelineScrub, let nextItem = replacement.currentItem,
                   scrub.intent.adopt(plan.subtitleRevision, replacing: original.subtitleRevision, id: scrubID) {
                    scrub.item = nextItem
                    timelineScrub = scrub
                }
                #endif
                await install(plan, autoPlay: autoPlay, subtitle: preferredSubtitle(for: plan), preparedPlayer: replacement)
                guard !Task.isCancelled, !didClose, activePlan?.subtitleRevision == plan.subtitleRevision,
                      player === replacement else { return }
                let landed = player.currentTime().seconds
                if landed.isFinite, abs(plan.sourcePosition(landed) - position) < 0.4 {
                    await reportTimelineLanding(landed, for: plan, playback: playback, scrubID: scrubID)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, !didClose, activePlan?.subtitleRevision == original.subtitleRevision,
                      player.currentItem === item else { return }
                localSeekError = error.localizedDescription
            }
        }
        localReanchorOperation = operation
        await operation.value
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
            switch presentation {
            case .catalog(let title, let start, let fileID, let profile, _, let tracks):
                try await client.startPlayback(title, startSeconds: start, selectedFileID: fileID,
                                               formFactor: formFactor, forProfile: profile, trackSelection: tracks)
            case .extra(let extra, let parent, let profile):
                try await client.startExtraPlayback(extra.id, parent: parent, forProfile: profile, formFactor: formFactor)
            }
        }
        do {
            let result = try await pending.value
            let scope = await result.automationScope()
            if Task.isCancelled || didClose {
                try? await result.stop(playerSeconds: nil)
                return
            }
            automationScope = scope
            playback = result
            await install(result.plan, autoPlay: true, subtitle: preferredSubtitle(for: result.plan))
            guard !didClose else { return }
            observePlayback(result)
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

    private func observePlayback(_ result: SiloPlaybackSession) {
        let observedPlayer = player
        timeObserver = observedPlayer.addPeriodicTimeObserver(forInterval: CMTime(seconds: 10, preferredTimescale: 1_000),
                                                      queue: .main) { [weak observedPlayer] time in
            Task { @MainActor in
                guard player === observedPlayer, !didClose, !isChangingPlaybackPlan, markerSeek == nil,
                      player.timeControlStatus == .playing, time.seconds.isFinite else { return }
                hasPlayed = true
                await reportProgress(result, playerSeconds: time.seconds, paused: false)
            }
        }
        if episodeBrowserRequest != nil {
            previewObserver = observedPlayer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10),
                                                              queue: .main) { [weak observedPlayer] time in
                MainActor.assumeIsolated {
                    guard player === observedPlayer, !didClose else { return }
                    if time.seconds.isFinite { lastObservedPlayerSeconds = time.seconds }
                    updateEpisodePreview()
                }
            }
        }
        pauseObservation = observedPlayer.observe(\.timeControlStatus, options: [.initial, .new]) { observed, _ in
            let status = observed.timeControlStatus
            Task { @MainActor in
                guard player === observed, !didClose else { return }
                #if os(iOS)
                transportStatus = status
                if status == .paused { actionChrome.reveal() }
                #endif
                guard finishedEpisode == nil, pendingEpisodeAdvance == nil,
                      !isChangingPlaybackPlan, markerSeek == nil else { return }
                if status == .playing {
                    hasPlayed = true
                    if let occurrence = watchingOccurrence { stillWatching.enter(occurrence, viewerSelected: viewerSelected) }
                }
                if status == .paused, observed.timeControlStatus == .paused, hasPlayed, !isHoldingTimelineScrub {
                    let position = player.currentTime().seconds
                    if !isPreparing, let occurrence = watchingOccurrence,
                       let duration = player.currentItem?.duration.seconds, duration.isFinite, position < duration - 0.1 {
                        stillWatching.noteActivity(in: occurrence)
                    }
                    await reportProgress(result, playerSeconds: position, paused: true)
                }
            }
        }
    }

    private func removePlaybackObservers() {
        pauseObservation = nil
        if let markerObserver { player.removeTimeObserver(markerObserver) }
        markerObserver = nil
        if let previewObserver { player.removeTimeObserver(previewObserver) }
        previewObserver = nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
    }

    private var isHoldingTimelineScrub: Bool {
        #if os(iOS)
        if let timelineScrub { return timelineScrub.isHolding && holdsTimelineScrub(timelineScrub.intent.id) }
        #endif
        return false
    }

    private var isChangingPlaybackPlan: Bool {
        qualityOperation != nil || audioOperation != nil || subtitleChange != nil ||
            remoteSubtitleRefresh != nil || credentialRenewal != nil || localReanchorOperation != nil
    }

    private func reportProgress(_ playback: SiloPlaybackSession, playerSeconds: Double, paused: Bool) async {
        let revision = activePlan?.subtitleRevision
        do {
            try await playback.progress(playerSeconds: playerSeconds, paused: paused)
        } catch {
            return
        }
        guard !didClose, !isPreparing, !isChangingPlaybackPlan, let plan = activePlan,
              plan.subtitleRevision == revision, plan.isHLS, plan.canChangeQuality else { return }
        // Checking unchanged credentials must leave the current transport and any held seek in place.
        do {
            guard try await playback.requiresHLSAuthorizationRenewal(for: plan) else { return }
        } catch is CancellationError {
            return
        } catch {
            handleHLSAuthorizationError(error, plan: plan)
            return
        }
        guard !Task.isCancelled, !didClose, !isPreparing, !isChangingPlaybackPlan,
              activePlan?.subtitleRevision == plan.subtitleRevision else { return }
        let position = player.currentTime().seconds
        credentialRenewal = Task {
            defer { credentialRenewal = nil }
            do {
                guard let updated = try await playback.renewHLSAuthorization(for: plan, playerSeconds: position),
                      !didClose, activePlan?.subtitleRevision == plan.subtitleRevision else { return }
                await install(updated, autoPlay: player.timeControlStatus != .paused, subtitle: preferredSubtitle(for: updated))
            } catch is CancellationError {
                return
            } catch {
                handleHLSAuthorizationError(error, plan: plan)
            }
        }
    }

    private func handleHLSAuthorizationError(_ error: Error, plan: SiloPlaybackPlan) {
        if !Task.isCancelled, !didClose, activePlan?.subtitleRevision == plan.subtitleRevision, onSessionError(error) { dismiss() }
    }

    private func changeQuality(_ selection: SiloPlaybackQuality) {
        guard selection != quality, !isChangingPlaybackPlan, let playback else { return }
        let position = player.currentTime().seconds
        let wasPlaying = player.timeControlStatus != .paused
        qualityOperation = Task {
            defer { qualityOperation = nil }
            player.pause()
            do {
                let plan = try await playback.changeQuality(selection, playerSeconds: position)
                guard !didClose else { return }
                quality = selection
                await install(plan, autoPlay: wasPlaying, subtitle: preferredSubtitle(for: plan))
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

    private func loadAudioChoices() async {
        guard let plan = activePlan, plan.supportsServerAudioSelection, let playback else {
            audioChoices = nil
            return
        }
        do {
            let tracks = try await withPlaybackSession { try await playback.audioTracks(for: plan) }
            guard !Task.isCancelled, !didClose, activePlan?.subtitleRevision == plan.subtitleRevision else { return }
            audioChoices = (plan.fileID, tracks)
        } catch {
            guard !Task.isCancelled, !didClose, activePlan?.subtitleRevision == plan.subtitleRevision else { return }
            audioChoices = nil
        }
    }

    private func changeAudio(_ track: SiloAudioTrack, for plan: SiloPlaybackPlan) {
        guard !didClose, let playback, activePlan?.subtitleRevision == plan.subtitleRevision,
              track.id != plan.selectedAudioID, !isChangingPlaybackPlan else { return }
        let position = player.currentTime().seconds
        let wasPlaying = player.timeControlStatus != .paused
        audioOperation = Task {
            defer { audioOperation = nil }
            player.pause()
            do {
                let updated = try await withPlaybackSession {
                    try await playback.changeAudio(track, for: plan, playerSeconds: position)
                }
                guard !didClose, activePlan?.subtitleRevision == plan.subtitleRevision else { return }
                await install(updated, autoPlay: wasPlaying, subtitle: preferredSubtitle(for: updated))
                guard !didClose, activePlan?.subtitleRevision == updated.subtitleRevision else { return }
                guard updated.supportsServerAudioSelection, updated.selectedAudioID == track.id else {
                    audioError = String(localized: "Silo couldn’t apply the selected audio track.")
                    return
                }
                await playback.rememberSeriesAudio(track, for: updated)
            } catch is CancellationError {
                if !didClose, wasPlaying { player.play() }
            } catch {
                guard !didClose else { return }
                audioError = error.localizedDescription
                if wasPlaying { player.play() }
            }
        }
    }

    private func withPlaybackSession<Value>(_ operation: () async throws -> Value) async throws -> Value {
        do {
            return try await operation()
        } catch {
            if onSessionError(error) {
                close()
                dismiss()
                throw CancellationError()
            }
            throw error
        }
    }

    private func applyRemoteSubtitle(_ saved: SiloRemoteSubtitleReceipt,
                                     presentation: RemoteSubtitlePresentation) async throws -> Bool {
        try Task.checkCancellation()
        guard !didClose, activePlan?.subtitleRevision == presentation.id, !isChangingPlaybackPlan else {
            throw CancellationError()
        }
        let position = player.currentTime().seconds
        // The player owns the replan once sent so closing the sheet cannot leave its session on an older plan.
        let refresh = Task {
            defer { remoteSubtitleRefresh = nil }
            let result = try await presentation.playback.refreshRemoteSubtitle(saved, for: presentation.plan,
                                                                               playerSeconds: position)
            guard !didClose, activePlan?.subtitleRevision == presentation.id else { throw CancellationError() }
            let track = result.track ?? preferredSubtitle(for: result.plan)
            await adoptSubtitlePlan(result.plan, replacing: presentation.plan, subtitle: track)
            return result.track != nil
        }
        remoteSubtitleRefresh = refresh
        return try await refresh.value
    }

    private func chooseLocalSubtitle(_ track: SiloSubtitleTrack?, for plan: SiloPlaybackPlan) {
        guard !isChangingPlaybackPlan else { return }
        if plan.embeddedSubtitles.selected != nil {
            changeEmbeddedSubtitle(nil, for: plan, followedBy: track)
            return
        }
        let intent = track.map { SiloSeriesSubtitleIntent.track($0.id) } ?? .off
        if subtitle == track, track == nil || subtitleCues != nil {
            rememberSeriesSubtitle(intent, for: plan)
        } else {
            selectSubtitle(track, for: plan, remembering: intent)
        }
    }

    private func changeEmbeddedSubtitle(_ choice: SiloEmbeddedSubtitleTrack?, for plan: SiloPlaybackPlan,
                                        followedBy localTrack: SiloSubtitleTrack? = nil) {
        guard !didClose, let playback, activePlan?.subtitleRevision == plan.subtitleRevision,
              !isChangingPlaybackPlan else { return }
        if choice == plan.embeddedSubtitles.selected {
            if let choice { rememberSeriesSubtitle(.track(choice.id), for: plan) }
            return
        }
        let position = player.currentTime().seconds
        subtitleChange = Task {
            defer { subtitleChange = nil }
            do {
                let updated = try await withPlaybackSession {
                    try await playback.changeEmbeddedSubtitle(choice, for: plan, playerSeconds: position)
                }
                guard !didClose, activePlan?.subtitleRevision == plan.subtitleRevision else { return }
                let selected = updated.embeddedSubtitles.selected
                let track = selected != nil ? updated.embeddedSubtitles.sidecar : localTrack.flatMap { requested in
                    let matches = updated.subtitles.filter { $0.matches(requested) }
                    return matches.count == 1 ? matches.first : nil
                }
                let applied = selected?.id == choice?.id && !updated.embeddedSubtitles.missingSidecar &&
                    (localTrack == nil || track != nil)
                let intent = (selected?.id ?? track?.id).map(SiloSeriesSubtitleIntent.track) ?? .off
                await adoptSubtitlePlan(updated, replacing: plan, subtitle: track, remembering: applied ? intent : nil)
                if !didClose, !applied {
                    subtitleError = String(localized: "Silo couldn’t apply the selected subtitle.")
                }
            } catch is CancellationError {
                return
            } catch {
                guard !didClose, activePlan?.subtitleRevision == plan.subtitleRevision else { return }
                subtitleError = error.localizedDescription
            }
        }
    }

    private func adoptSubtitlePlan(_ plan: SiloPlaybackPlan, replacing previous: SiloPlaybackPlan,
                                   subtitle: SiloSubtitleTrack?, remembering intent: SiloSeriesSubtitleIntent? = nil) async {
        let sameBurnedSubtitle = plan.embeddedSubtitles.burnedSubtitleID == previous.embeddedSubtitles.burnedSubtitleID
        if sameBurnedSubtitle, plan.url == previous.url, plan.timelineOffset == previous.timelineOffset,
           player.currentItem != nil {
            activePlan = plan
            selectSubtitle(subtitle, for: plan, remembering: intent)
        } else {
            await install(plan, autoPlay: player.timeControlStatus != .paused, subtitle: subtitle, remembering: intent)
        }
    }

    private func install(_ plan: SiloPlaybackPlan, autoPlay: Bool, subtitle track: SiloSubtitleTrack?,
                         remembering intent: SiloSeriesSubtitleIntent? = nil, preparedPlayer: AVPlayer? = nil) async {
        isPreparing = true
        errorMessage = nil
        itemObservation = nil
        speedDurationObservation = nil
        defaultSpeedObservation = nil
        videoSpeedOptions = []
        let item = preparedPlayer?.currentItem ?? AVPlayerItem(url: plan.url)
        clearEpisodePreview()
        lastObservedPlayerSeconds = nil
        activePlan = plan
        if let preparedPlayer, preparedPlayer.currentItem === item {
            let previousPlayer = player
            removePlaybackObservers()
            preparedPlayer.volume = previousPlayer.volume
            preparedPlayer.isMuted = previousPlayer.isMuted
            preparedPlayer.allowsExternalPlayback = previousPlayer.allowsExternalPlayback
            previousPlayer.pause()
            player = preparedPlayer
            previousPlayer.replaceCurrentItem(with: nil)
        } else {
            player.replaceCurrentItem(with: item)
        }
        player.defaultRate = PlaybackVideoSpeedSelection.shared.speed.rawValue
        selectSubtitle(track, for: plan, remembering: intent)
        itemObservation = item.observe(\.status, options: [.initial, .new]) { observed, _ in
            let status = observed.status
            let message = observed.error?.localizedDescription
            Task { @MainActor in
                guard !didClose, player.currentItem === item else { return }
                switch status {
                case .readyToPlay:
                    updateVideoSpeedOptions(for: item)
                    isPreparing = false
                case .failed:
                    isPreparing = false
                    errorMessage = message ?? "This stream couldn’t be played."
                default: break
                }
            }
        }
        speedDurationObservation = item.observe(\.duration, options: [.new]) { item, _ in
            Task { @MainActor in
                guard !didClose, player.currentItem === item else { return }
                updateVideoSpeedOptions(for: item)
            }
        }
        defaultSpeedObservation = player.observe(\.defaultRate, options: [.new]) { _, _ in
            Task { @MainActor in
                guard !didClose, player.currentItem === item,
                      let speed = PlaybackVideoSpeed(rawValue: player.defaultRate),
                      videoSpeedOptions.contains(speed), videoSpeed != speed else { return }
                videoSpeed = speed
                PlaybackVideoSpeedSelection.shared.speed = speed
            }
        }
        if plan.startSeconds > 0 {
            let start = CMTime(seconds: plan.startSeconds, preferredTimescale: 1_000)
            _ = await player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if preparedPlayer != nil, !didClose, let playback { observePlayback(playback) }
        if autoPlay, !didClose { player.play() }
    }

    private func updateVideoSpeedOptions(for item: AVPlayerItem) {
        let options = PlaybackVideoSpeed.options(for: item)
        guard videoSpeedOptions != options else { return }
        videoSpeedOptions = options
        let preference = PlaybackVideoSpeedSelection.shared.speed
        videoSpeed = options.contains(preference) ? preference : .normal
        videoSpeed.apply(to: player)
    }

    private func selectVideoSpeed(_ speed: PlaybackVideoSpeed) {
        guard offersVideoSpeed, videoSpeedOptions.contains(speed), speed != videoSpeed else { return }
        #if os(iOS)
        actionChrome.reveal()
        #endif
        speed.apply(to: player)
        videoSpeed = speed
        PlaybackVideoSpeedSelection.shared.speed = speed
    }

    private func preferredSubtitle(for plan: SiloPlaybackPlan) -> SiloSubtitleTrack? {
        if plan.embeddedSubtitles.selected != nil { return plan.embeddedSubtitles.sidecar }
        if activePlan?.fileID != plan.fileID {
            return plan.subtitles.first { $0.id == plan.selectedSubtitleID }
        }
        guard let subtitle else { return nil }
        let matches = plan.subtitles.filter { $0.matches(subtitle) }
        return matches.count == 1 ? matches.first : nil
    }

    private func selectSubtitle(_ track: SiloSubtitleTrack?, for plan: SiloPlaybackPlan,
                                remembering intent: SiloSeriesSubtitleIntent? = nil) {
        guard !didClose, activePlan?.subtitleRevision == plan.subtitleRevision else { return }
        subtitleOperation?.cancel()
        subtitleOperation = nil
        subtitle = track
        subtitleCues = nil
        subtitleError = nil
        guard let track else {
            if let intent { rememberSeriesSubtitle(intent, for: plan) }
            return
        }
        guard let playback else { return }
        subtitleOperation = Task {
            defer {
                if !Task.isCancelled, !didClose, activePlan?.subtitleRevision == plan.subtitleRevision {
                    subtitleOperation = nil
                }
            }
            do {
                let cues = try await playback.loadSubtitle(track, for: plan)
                guard !Task.isCancelled, !didClose, activePlan?.subtitleRevision == plan.subtitleRevision,
                      subtitle == track else { return }
                subtitleCues = cues
                if let intent { rememberSeriesSubtitle(intent, for: plan) }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, !didClose, activePlan?.subtitleRevision == plan.subtitleRevision,
                      subtitle == track else { return }
                subtitle = nil
                if onSessionError(error) { dismiss() }
                else { subtitleError = error.localizedDescription }
            }
        }
    }

    private func rememberSeriesSubtitle(_ intent: SiloSeriesSubtitleIntent, for plan: SiloPlaybackPlan) {
        guard !didClose, let playback, activePlan?.subtitleRevision == plan.subtitleRevision else { return }
        Task { await playback.rememberSeriesSubtitle(intent, for: plan) }
    }

    private func loadMarkers() async {
        guard let planID = markerPlanID, let plan = activePlan, let playback else {
            markerResponse = nil
            markerPrompt = nil
            return
        }
        if markerResponse?.fileID != plan.fileID {
            markerResponse = nil
            markerPrompt = nil
            markerState = SiloMarkerPlaybackState()
        }
        guard let response = try? await playback.loadMarkers(for: plan), !Task.isCancelled, !didClose,
              markerPlanID == planID else { return }
        markerResponse = (plan.fileID, response)
        if markerObserver == nil {
            markerObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { _ in
                Task { @MainActor in updateMarkerPrompt() }
            }
        }
        updateMarkerPrompt()
    }

    private func updateMarkerPrompt() {
        guard !didClose, finishedEpisode == nil, !isPreparing, !isChangingPlaybackPlan, !isHoldingTimelineScrub,
              markerSeek == nil, let plan = activePlan, let response = markerResponse, response.fileID == plan.fileID else {
            if markerPrompt != nil { markerPrompt = nil }
            return
        }
        let playerTime = player.currentTime().seconds
        guard playerTime.isFinite else { return }
        let playerDuration = player.currentItem?.duration.seconds
        let sourceDuration = playerDuration.flatMap { $0.isFinite && $0 > 0 ? plan.sourcePosition($0) : nil }
        let decision = markerState.decision(at: plan.sourcePosition(playerTime),
            in: response.value.markers(sourceDuration: sourceDuration), preferences: PlaybackMarkerPreferences(raw: markerActions))
        switch decision {
        case .none:
            if markerPrompt != nil { markerPrompt = nil }
        case .prompt(let marker):
            if markerPrompt != marker { markerPrompt = marker }
        case .automatic(let marker):
            skipMarker(marker)
        }
    }

    private func loadCreditNextUp() async {
        guard let request = creditNextUpRequest, case .catalog(let title, _, _, _, _, _) = presentation,
              let next = try? await client.nextPlaybackEpisode(after: title, in: request.episode.scope,
                                                                forProfile: request.episode.profile),
              !Task.isCancelled, !didClose, creditNextUpRequest == request else { return }
        creditNextUp = (request, next)
    }

    private func skipMarker(_ marker: SiloPlaybackMarker, nextEpisodeID: String? = nil, viewerInitiated: Bool = false) {
        guard !didClose, !isChangingPlaybackPlan, markerSeek == nil, let playback, let plan = activePlan else { return }
        let playerTime = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? .nan
        let initialSource = plan.sourcePosition(playerTime)
        guard let target = marker.playerTarget(offset: plan.timelineOffset, duration: duration, position: playerTime),
              marker.start <= initialSource, initialSource < marker.end else { return }
        if viewerInitiated, let occurrence = watchingOccurrence { stillWatching.noteActivity(in: occurrence) }
        markerState.consume(marker)
        markerPrompt = nil
        isSeekingPastCredits = marker.kind == .credits
        markerSeek = Task {
            defer {
                markerSeek = nil
                isSeekingPastCredits = false
                let reachedNaturalEnd = endedDuringCreditSeek
                endedDuringCreditSeek = false
                if reachedNaturalEnd, !didClose { finishEpisode() }
            }
            let sought = await player.seek(to: CMTime(seconds: target, preferredTimescale: 1_000),
                                           toleranceBefore: .zero, toleranceAfter: .zero)
            guard sought, !Task.isCancelled, !didClose, activePlan?.subtitleRevision == plan.subtitleRevision else { return }
            let landed = player.currentTime().seconds
            guard landed.isFinite else { return }
            let paused = player.timeControlStatus == .paused
            if marker.kind != .credits {
                await reportProgress(playback, playerSeconds: landed, paused: paused)
                return
            }
            let skip = SiloCreditSkip(marker: marker, offset: plan.timelineOffset, playerDuration: duration)
            guard (try? await playback.acknowledgeCreditSkip(marker, playerSeconds: landed, playerDuration: duration,
                                                            paused: paused, for: plan)) != nil,
                  skip.isTerminal, !Task.isCancelled, !didClose, activePlan?.subtitleRevision == plan.subtitleRevision else { return }

            markerSeek = nil
            stopThenAdvance(forProfile: episodeBrowserRequest?.profile, afterStop: {
                await playback.markStoppedCreditSkip(for: plan)
            }) {
                try await resolveFollowingEpisode(expectedID: nextEpisodeID, using: currentEpisodePreview)
            }
        }
    }

    private var playbackAutomation: PlaybackAutomationOptions {
        guard let automationScope, let accounts else { return PlaybackAutomationOptions() }
        return accounts.playbackAutomation(for: automationScope)
    }

    private var autoplayNextEpisode: Bool { playbackAutomation.autoplay }

    private var currentEpisodePreview: EpisodePreview? {
        guard let episodePreview, activePlan?.subtitleRevision == episodePreview.planID,
              episodeBrowserRequest == episodePreview.request, playbackAutomation.display == episodePreview.display else { return nil }
        return episodePreview
    }

    private func updateEpisodePreview() {
        guard !didClose, hasPlayed, !isPreparing, finishedEpisode == nil, pendingEpisodeAdvance == nil,
              !isChangingPlaybackPlan, markerSeek == nil,
              !previewDismissed, let request = episodeBrowserRequest, let plan = activePlan,
              case .catalog(let title, _, _, _, _, _) = presentation else { return }
        let display = playbackAutomation.display
        guard display != .disabled, let duration = player.currentItem?.duration.seconds,
              duration.isFinite, duration > 0 else { return }
        let position = player.currentTime().seconds
        guard position.isFinite else { return }
        let window = episodePreviewWindow(position: position, duration: duration, plan: plan)
        guard display.includes(window) else {
            if plan.sourcePosition(position) < plan.sourcePosition(duration) { clearEpisodePreview() }
            return
        }
        guard currentEpisodePreview == nil else { return }
        clearEpisodePreview()
        let id = UUID()
        let lookup = Task<SiloQueuedEpisode?, Never> {
            do {
                let next = try await client.nextPlaybackEpisode(after: title, in: request.scope, forProfile: request.profile)
                guard await client.activeProfile == request.profile, !Task.isCancelled,
                      episodePreview?.id == id, currentEpisodePreview != nil else { return nil }
                if !didClose { episodePreview?.next = next }
                return next
            } catch {
                if !Task.isCancelled, !didClose, !(error is CancellationError) { _ = onSessionError(error) }
                return nil
            }
        }
        episodePreview = EpisodePreview(id: id, request: request, planID: plan.subtitleRevision,
                                        display: display, lookup: lookup)
    }

    private func episodePreviewWindow(position: Double, duration: Double, plan: SiloPlaybackPlan) -> PlaybackNextUpWindow {
        guard position.isFinite, duration.isFinite, duration > 0 else { return .outside }
        let timeline = PlaybackTimeline(policy: nil, offset: plan.timelineOffset, duration: plan.sourcePosition(duration))
        return timeline.nextUpWindow(at: plan.sourcePosition(position))
    }

    private func clearEpisodePreview() {
        episodePreview?.lookup.cancel()
        if episodePreview != nil { episodePreview = nil }
    }

    private func playPreviewSuccessor() {
        guard !didClose, !previewDismissed, finishedEpisode == nil, !isChangingPlaybackPlan,
              let preview = currentEpisodePreview, let next = preview.next, let plan = activePlan,
              let duration = player.currentItem?.duration.seconds,
              preview.display.includes(episodePreviewWindow(position: player.currentTime().seconds, duration: duration,
                                                            plan: plan)) else { return }
        offerEpisodeAdvance(next, completedPlayerSeconds: duration, keepingFrame: false)
    }

    private func finishEpisode() {
        guard !didClose, finishedEpisode == nil, pendingEpisodeAdvance == nil else { return }
        guard hasPlayed, !isChangingPlaybackPlan, let request = episodeBrowserRequest else {
            close()
            dismiss()
            return
        }
        let playerSeconds = player.currentTime().seconds
        let preview = currentEpisodePreview
        if !previewDismissed, let timeout = playbackAutomation.siloNextUpTimeout, let plan = activePlan, playerSeconds.isFinite,
           case .catalog(let title, _, _, _, _, _) = presentation {
            holdFinishedEpisode(title, request: request, plan: plan, playerSeconds: playerSeconds,
                                timeout: timeout, using: preview)
        } else if autoplayNextEpisode {
            stopThenAdvance(forProfile: request.profile) { try await resolveFollowingEpisode(using: preview) }
        } else {
            close()
            dismiss()
        }
    }

    private func holdFinishedEpisode(_ title: SiloTitle, request: SiloEpisodeBrowserRequest,
                                     plan: SiloPlaybackPlan, playerSeconds: Double, timeout: PlaybackNextUpTimeout,
                                     using preview: EpisodePreview?) {
        finishedEpisode = FinishedEpisode(request: request, planID: plan.subtitleRevision,
                                         playerSeconds: playerSeconds, timeout: timeout)
        player.pause()
        showEpisodes = false
        remoteSubtitles = nil
        markerPrompt = nil
        creditNextUp = nil
        advanceOperation = Task {
            do {
                if let next = try await resolveEpisodeCandidate(after: title, request: request, using: preview),
                   await client.activeProfile == request.profile, !Task.isCancelled, !didClose,
                   activePlan?.subtitleRevision == plan.subtitleRevision, playbackAutomation.siloNextUpTimeout == timeout {
                    finishedEpisode?.next = next
                    return
                }
            } catch {
                if !Task.isCancelled, !(error is CancellationError) { _ = onSessionError(error) }
            }
            guard !Task.isCancelled, !didClose else { return }
            close()
            dismiss()
        }
    }

    private var nextUpCountdown: NextUpCountdown? {
        guard !didClose, pendingEpisodeAdvance == nil, let finishedEpisode, !finishedEpisode.isAdvancing,
              let next = finishedEpisode.next, finishedEpisode.timeout != .off, playbackAutomation.siloNextUpTimeout == finishedEpisode.timeout,
              activePlan?.subtitleRevision == finishedEpisode.planID else { return nil }
        return NextUpCountdown(planID: finishedEpisode.planID, request: finishedEpisode.request,
                               nextEpisodeID: next.title.id, timeout: finishedEpisode.timeout, autoplay: autoplayNextEpisode)
    }

    private func countDownToNextEpisode() async {
        guard let countdown = nextUpCountdown else { return }
        do {
            try await countdown.timeout.countDown { nextUpSecondsRemaining = $0 }
            guard await client.activeProfile == countdown.request.profile,
                  !Task.isCancelled, nextUpCountdown == countdown else { return }
            if countdown.autoplay {
                playFinishedEpisodeSuccessor()
            } else {
                close()
                dismiss()
            }
        } catch is CancellationError {
            return
        } catch {
            return
        }
    }

    private func playFinishedEpisodeSuccessor() {
        guard !didClose, let finishedEpisode, !finishedEpisode.isAdvancing, let next = finishedEpisode.next,
              playbackAutomation.siloNextUpTimeout == finishedEpisode.timeout,
              activePlan?.subtitleRevision == finishedEpisode.planID else { return }
        offerEpisodeAdvance(next, completedPlayerSeconds: finishedEpisode.playerSeconds, keepingFrame: true)
    }

    private func offerEpisodeAdvance(_ next: SiloQueuedEpisode, completedPlayerSeconds: Double, keepingFrame: Bool) {
        guard let occurrence = watchingOccurrence, let plan = activePlan, pendingEpisodeAdvance == nil else { return }
        let handoff = SiloStillWatchingState.Handoff(occurrence: occurrence, planID: plan.subtitleRevision,
                                                    nextEpisodeID: next.title.id)
        let advance = PendingEpisodeAdvance(handoff: handoff, next: next, playerSeconds: completedPlayerSeconds,
                                            keepsFrame: keepingFrame)
        if stillWatching.hold(handoff, behavior: playbackAutomation.stillWatching) {
            pendingEpisodeAdvance = advance
            player.pause()
            if !keepingFrame, let playback {
                let position = player.currentTime().seconds
                Task {
                    guard !didClose, pendingEpisodeAdvance?.handoff == handoff else { return }
                    try? await playback.progress(playerSeconds: position, paused: true, timeout: 5)
                }
            }
        } else {
            commitEpisodeAdvance(advance)
        }
    }

    private func resolveStillWatching(continueWatching: Bool) {
        guard let advance = pendingEpisodeAdvance else { return }
        advanceOperation = Task {
            let profile = await client.activeProfile
            guard !Task.isCancelled, pendingEpisodeAdvance?.handoff == advance.handoff else { return }
            let current = profile == advance.handoff.occurrence.profile && isCurrent(advance)
                ? advance.handoff : nil
            let decision = stillWatching.resolve(continueWatching: continueWatching, current: current)
            pendingEpisodeAdvance = nil
            switch decision {
            case .advance:
                commitEpisodeAdvance(advance)
            case .done:
                close(finishedPlayerSeconds: advance.playerSeconds)
                dismiss()
            case .none:
                if profile != advance.handoff.occurrence.profile {
                    close()
                    dismiss()
                }
            }
        }
    }

    private func isCurrent(_ advance: PendingEpisodeAdvance) -> Bool {
        let candidate = finishedEpisode?.next ?? currentEpisodePreview?.next
        return !didClose && watchingOccurrence == advance.handoff.occurrence
            && activePlan?.subtitleRevision == advance.handoff.planID && candidate?.title.id == advance.handoff.nextEpisodeID
    }

    private func commitEpisodeAdvance(_ advance: PendingEpisodeAdvance) {
        guard isCurrent(advance) else { return }
        finishedEpisode?.isAdvancing = true
        let profile = advance.handoff.occurrence.profile
        stopThenAdvance(forProfile: profile, keepingFrame: advance.keepsFrame, finishedPlayerSeconds: advance.playerSeconds) {
            .catalog(advance.next.title, start: 0, selectedFileID: nil, forProfile: profile, seasonContext: advance.next.scope)
        }
    }

    private func resolveFollowingEpisode(expectedID: String? = nil,
                                         using preview: EpisodePreview? = nil) async throws -> SiloPlayerPresentation? {
        guard expectedID != nil || autoplayNextEpisode, let request = episodeBrowserRequest,
              case .catalog(let title, _, _, _, _, _) = presentation,
              let next = try await resolveEpisodeCandidate(after: title, request: request, using: preview),
              expectedID.map({ $0 == next.title.id }) ?? autoplayNextEpisode else { return nil }
        return .catalog(next.title, start: 0, selectedFileID: nil, forProfile: request.profile, seasonContext: next.scope)
    }

    private func resolveEpisodeCandidate(after title: SiloTitle, request: SiloEpisodeBrowserRequest,
                                         using preview: EpisodePreview?) async throws -> SiloQueuedEpisode? {
        if let preview { return await preview.lookup.value }
        return try await client.nextPlaybackEpisode(after: title, in: request.scope, forProfile: request.profile)
    }

    private func stopThenAdvance(forProfile profile: SiloClient.ProfileIdentity?, keepingFrame: Bool = false,
                                 finishedPlayerSeconds: Double? = nil, viewerSelected: Bool = false,
                                 afterStop: @escaping () async -> Void = {},
                                 resolve: @escaping () async throws -> SiloPlayerPresentation?) {
        guard let stop = close(requireConfirmedStop: true, keepingFrame: keepingFrame,
                               finishedPlayerSeconds: finishedPlayerSeconds) else {
            dismiss()
            return
        }
        advanceOperation = Task {
            do {
                try await stop.value
                try Task.checkCancellation()
                await afterStop()
                try Task.checkCancellation()
                if let next = try await resolve(), await client.activeProfile == profile {
                    try Task.checkCancellation()
                    onAdvance(next, viewerSelected)
                    return
                }
            } catch {
                if !Task.isCancelled, !(error is CancellationError) { _ = onSessionError(error) }
            }
            if !Task.isCancelled { dismiss() }
        }
    }

    @discardableResult
    private func close(requireConfirmedStop: Bool = false, keepingFrame: Bool = false,
                       finishedPlayerSeconds: Double? = nil) -> Task<Void, Error>? {
        guard !didClose else { return nil }
        didClose = true
        if let occurrence = watchingOccurrence { stillWatching.cancel(occurrence) }
        pendingEpisodeAdvance = nil
        qualityOperation?.cancel()
        localReanchorOperation?.cancel()
        audioOperation?.cancel()
        subtitleOperation?.cancel()
        subtitleChange?.cancel()
        remoteSubtitleRefresh?.cancel()
        credentialRenewal?.cancel()
        chapterSelection = nil
        #if os(iOS)
        timelineScrub = nil
        #endif
        remoteSubtitles = nil
        showEpisodes = false
        subtitleCues = nil
        itemObservation = nil
        speedDurationObservation = nil
        defaultSpeedObservation = nil
        markerSeek?.cancel()
        removePlaybackObservers()
        markerPrompt = nil
        creditNextUp = nil
        if !requireConfirmedStop { clearEpisodePreview() }
        let position = finishedPlayerSeconds ?? finishedEpisode?.playerSeconds
            ?? (hasPlayed ? player.currentTime().seconds : nil)
        player.pause()
        if !keepingFrame { player.replaceCurrentItem(with: nil) }
        let finished = playback
        playback = nil
        guard let finished else { return nil }
        let plan = activePlan
        return Task { try await finished.stop(playerSeconds: position, plan: plan, requireConfirmedStop: requireConfirmedStop) }
    }
}
