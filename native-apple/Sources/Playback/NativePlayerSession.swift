import AVFoundation
import CoreGraphics
import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

@MainActor
@Observable
final class NativePlayerSession {
    typealias EditLoader = (PlaybackRequest, PlaybackServer.Stream) async throws -> EdlPlaybackPolicy?
    typealias ServerFactory = (PlaybackRequest, URL) -> PlaybackServer

    enum Prompt: Equatable {
        case edit(String)
        case playback(String, canTranscode: Bool)

        var message: String {
            switch self {
            case .edit(let message), .playback(let message, _): message
            }
        }

        var title: String {
            switch self {
            case .edit: "Playback Edits Unavailable"
            case .playback: "Playback Unavailable"
            }
        }
    }

    let player = AVPlayer()
    @ObservationIgnored private var certificatePlayback: CertificateProgressivePlayback?
    @ObservationIgnored private var protectedHLS: ProtectedHLSPlayback?
    private let mediaTracks = NativeMediaTracks()
    private(set) var isLoading = true
    #if MOONFIN_AETHER_COMPATIBILITY
    private(set) var compatibilityPlayback: AetherCompatibilityPlayback?
    @ObservationIgnored private var compatibilityClock: Task<Void, Never>?
    @ObservationIgnored private var compatibilityError: NSError?
    @ObservationIgnored private var compatibilityAttempted = false
    @ObservationIgnored private var playedNativeFrame = false

    var compatibilityHasFirstFrame: Bool { compatibilityPlayback?.hasFirstFrame == true }
    var compatibilityIsPaused: Bool { compatibilityPlayback?.paused == true }
    var compatibilityIsPlaying: Bool { compatibilityPlayback?.isPlaying == true }

    private var downloadedCompatibilityPlayback: AetherCompatibilityPlayback? {
        request.downloadedMatroskaPlayback == nil ? nil : compatibilityPlayback
    }

    var canUseCompatibilityPlayback: Bool {
        guard let stream, !compatibilityAttempted, prompt != nil, !hasExplicitPlexTracks,
              request.trackSelection?.nativeJellyfinMovieSidecar == nil,
              request.trackSelection?.nativeJellyfinMovieEmbeddedText == nil,
              request.trackSelection?.nativeJellyfinMovieAudio == nil else { return false }
        if request.localURL != nil {
            guard request.downloadedMatroskaPlayback?.permits(request, url: stream.url) == true else { return false }
        } else {
            guard let base = request.serverURL, PlaybackHTTP.sameOrigin(base, stream.url) else { return false }
        }
        let appleFormatErrors = [AVError.fileFormatNotRecognized.rawValue, AVError.decoderNotFound.rawValue,
                                 AVError.formatUnsupported.rawValue]
        let unsupported = compatibilityError.map {
            $0.domain == AVFoundationErrorDomain && appleFormatErrors.contains($0.code)
        } ?? false
        return AetherCompatibilityPolicy.isEligible(method: stream.method, isAudio: request.isAudio, isLive: request.isLive,
            hasEDL: timeline.policy?.hasActions == true, synchronized: startsPaused, airPlayActive: airPlayActive,
            multipart: hasMultipleParts, playedFirstFrame: playedNativeFrame, hasUnsupportedFormatError: unsupported)
    }
    #endif

    private var allowsMatroskaNegotiation: Bool {
        #if MOONFIN_AETHER_COMPATIBILITY
        return !startsPaused && !request.isAudio && !request.isLive && !airPlayActive
        #else
        return false
        #endif
    }

    #if MOONFIN_AETHER_COMPATIBILITY
    private var airPlayActive: Bool {
        player.isExternalPlaybackActive
            || AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }
    #endif

    private(set) var isFinished = false
    private(set) var nextUpWindow = PlaybackNextUpWindow.outside
    private var finishedPlexNextUpFile: PlexDirectEpisodeFile?
    private var finishedPlexNextUpSplitChild: PlexSplitNextUpChild?
    private var finishedPlexNextUpTracks: PlaybackEpisodeTrackSelection?
    var verifiedPlexNextUpFile: PlexDirectEpisodeFile? {
        #if os(iOS)
        if isFinished { return finishedPlexNextUpFile }
        guard startedReporting, !isLoading, prompt == nil,
              let stream, let media = stream.plexMedia, stream.sourceID == media.sourceID else { return nil }
        let capped = permitsEpisodeTrackScope && request.serverKind == .plex && request.deviceID?.isEmpty == false
            && stream.method == "Transcode" && request.maxStreamingBitrate != nil
            && stream.verifiedPlexNextUpBitrate == request.maxStreamingBitrate
        guard permitsPlexEpisodeTracks(for: stream) || capped else { return nil }
        #if MOONFIN_AETHER_COMPATIBILITY
        guard compatibilityPlayback == nil else { return nil }
        #endif
        return PlexDirectEpisodeFile(media: media)
        #else
        return nil
        #endif
    }

    var verifiedPlexNextUpSplitChild: PlexSplitNextUpChild? {
        #if os(iOS)
        if isFinished { return finishedPlexNextUpSplitChild }
        guard observesNextUp, permitsEpisodeTrackScope, request.serverKind == .plex, request.deviceID?.isEmpty == false,
              request.trackSelection?.isExplicit != true, startedReporting, !seeking, !isLoading, prompt == nil,
              let child = stream?.verifiedFinalSplitChild, child.rendition == request.plexSplitEpisode,
              child.isCapped ? (request.maxStreamingBitrate ?? 0) > 0 : request.maxStreamingBitrate == nil else { return nil }
        return child
        #else
        return nil
        #endif
    }

    var finishedReport: PlaybackFinishReport? {
        guard isFinished, let reportTask else { return nil }
        return PlaybackFinishReport(stop: reportTask, plexFile: finishedPlexNextUpFile, plexTracks: finishedPlexNextUpTracks,
                                    plexSplitChild: finishedPlexNextUpSplitChild,
                                    jellyfinPrimarySubtitle: finishedJellyfinPrimarySubtitle,
                                    jellyfinEmbeddedTracks: finishedJellyfinEmbeddedTracks,
                                    jellyfinHLSAudio: finishedJellyfinHLSAudio,
                                    jellyfinHLSExternalSubRip: finishedJellyfinHLSExternalSubRip,
                                    jellyfinDirectEpisodeText: finishedJellyfinDirectEpisodeText,
                                    finishedExactJellyfinEpisodeForOriginal: finishedExactJellyfinEpisodeForOriginal,
                                    finishedExactJellyfinMusicDirectPlay: finishedExactJellyfinMusicDirectPlay,
                                    finishedExactTVAlbumEncoder: finishedExactTVAlbumEncoder)
    }
    private(set) var isCinemaPrerollPlaying = false
    private(set) var prompt: Prompt?
    private(set) var marker: PlaybackServer.Segment?
    #if os(iOS)
    private(set) var automaticCreditsLandedItem: AVPlayerItem?
    private(set) var manualMarkerSeekID: UUID?
    @ObservationIgnored private var markerSeekFence: (item: ObjectIdentifier, deadline: ContinuousClock.Instant)?
    private static let markerSeekQuietInterval = Duration.milliseconds(1200)
    #endif
    private(set) var navigation = PlaybackNavigationMetadata()
    #if os(tvOS)
    private var tvAlternateEditionChapters: [TitleChapter] = []
    private var verifiedTVAlbumChapterRead = false
    #endif
    private var navigationLoaded = false
    private(set) var currentAudioChapter: PlaybackChapter?
    private var confirmedMusicLibrary = false
    private(set) var audiobookPlaybackState = AudiobookPlaybackState()
    private(set) var audiobookSpeed: Double = 1
    private(set) var videoPlaybackSpeed = PlaybackVideoSpeed.normal
    private var nativeVideoSpeedOptions: [PlaybackVideoSpeed] = []
    private(set) var audiobookSleepStatus: AudiobookSleepTimer.Status?
    private(set) var expiredAudiobookSleep: AudiobookSleepTimer.Setting?
    private(set) var playbackInformation: PlaybackInformation?
    private(set) var hasMultipleParts = false
    private(set) var liveTVTimeShift: LiveTVTimeShiftState?
    private(set) var isSeekingLiveTV = false
    private(set) var liveRecoveryAttempt: Int?
    private(set) var isReconnectingJellyfinHLS = false
    private(set) var externalSubtitleTracks: [PlaybackSubtitleTrack] = []
    private(set) var burnedSubtitleTracks: [ServerRenderedSubtitleTrack] = []
    private(set) var selectedBurnedSubtitleID: Int?
    private(set) var isSwitchingBurnedSubtitle = false
    private(set) var streamingQuality: StreamingQuality
    private(set) var isChangingStreamingQuality = false
    var streamingQualityError: String?
    private(set) var selectedExternalSubtitle: Int?
    private(set) var primarySubtitleDelayMilliseconds = 0
    private(set) var primarySubtitlePresentation: PlaybackSubtitlePresentation?
    var subtitleText: String? { primarySubtitlePresentation?.text }
    private(set) var selectedSecondaryExternalSubtitle: Int?
    private(set) var secondarySubtitlePresentation: PlaybackSubtitlePresentation?
    var secondarySubtitleText: String? { secondarySubtitlePresentation?.text }
    private(set) var secondarySubtitleDelay: Double = 0
    var subtitleError: String?
    var audioTrackError: String?
    private(set) var isSwitchingCappedPlexAudio = false

    var cappedPlexAudioChoices: [PlexPreplayAudio.Choice] {
        #if os(iOS)
        guard !startsPaused, !isFinished, !isLoading, prompt == nil else { return [] }
        return stream?.cappedPlexAudioChoices ?? []
        #else
        return []
        #endif
    }

    var selectedCappedPlexAudio: Int? { stream?.plexPart?.selectedAudioID }

    var audioTracks: [NativeMediaTrack] { mediaTracks.audioTracks }
    var embeddedSubtitleTracks: [NativeMediaTrack] { mediaTracks.embeddedSubtitleTracks }
    var selectedAudioTrack: NativeMediaTrack.ID? { mediaTracks.selectedAudioTrack }
    var selectedEmbeddedSubtitle: NativeMediaTrack.ID? { mediaTracks.selectedEmbeddedSubtitle }
    var canTurnSubtitlesOff: Bool { mediaTracks.canTurnSubtitlesOff }

    var offersPrimarySubtitleTracks: Bool {
        !embeddedSubtitleTracks.isEmpty || !externalSubtitleTracks.isEmpty || !burnedSubtitleTracks.isEmpty
            || !localEmbeddedPGSTracks.isEmpty
    }

    var offersDownloadedSubtitleOff: Bool {
        #if MOONFIN_AETHER_COMPATIBILITY
        downloadedCompatibilityPlayback != nil
        #else
        false
        #endif
    }

    var localEmbeddedPGSTracks: [PlaybackSubtitleTrack] {
        #if MOONFIN_AETHER_COMPATIBILITY
        downloadedCompatibilityPlayback?.embeddedPGSTracks ?? []
        #else
        []
        #endif
    }

    var selectedLocalEmbeddedPGS: Int? {
        localEmbeddedPGSTracks.first { $0.id == selectedExternalSubtitle }?.id
    }

    var externalPrimarySubtitleTracks: [PlaybackSubtitleTrack] {
        let embedded = Set(localEmbeddedPGSTracks.map(\.id))
        return externalSubtitleTracks.filter { !embedded.contains($0.id) }
    }

    var streamedJellyfinEmbeddedPGSTracks: [PlaybackSubtitleTrack] {
        guard !startsPaused, !isFinished, !isLoading, request.cinemaPreroll == nil,
              let stream, !stream.hasEncodedJellyfinSubtitle, jellyfinPGSClient(for: stream) != nil else { return [] }
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone, player.currentItem != nil,
              stream.sessionID?.isEmpty == false, stream.url.pathExtension.lowercased() == "m3u8" else { return [] }
        #endif
        return stream.jellyfinBitmapTracks.map {
            PlaybackSubtitleTrack(id: $0.id, title: $0.title, supportsSecondary: false, savedFormat: .pgs)
        }
    }

    var selectedStreamedJellyfinEmbeddedPGS: Int? {
        streamedJellyfinEmbeddedPGSTracks.first { $0.id == selectedExternalSubtitle }?.id
    }

    func selectStreamedJellyfinEmbeddedPGS(_ id: Int) {
        guard streamedJellyfinEmbeddedPGSTracks.contains(where: { $0.id == id }) else { return }
        #if os(iOS)
        selectExternalSubtitle(id, mode: .streamedJellyfinBitmap)
        #else
        selectExternalSubtitle(id)
        #endif
    }

    #if os(iOS)
    func clearIPhoneStreamedJellyfinEmbeddedPGS() -> Bool {
        guard selectedStreamedJellyfinEmbeddedPGS != nil else { return false }
        rememberEpisodeSubtitle(.jellyfinEmbeddedPGS(nil))
        selectExternalSubtitle(nil)
        if mediaTracks.canSelectEmbeddedSubtitle(nil) { mediaTracks.selectEmbeddedSubtitle(nil) }
        onActivity?()
        return true
    }
    #endif

    #if os(tvOS)
    var canClearTVExternalSubtitle: Bool {
        if selectedStreamedJellyfinEmbeddedPGS != nil { return true }
        guard request.serverKind == .jellyfin, let selectedExternalSubtitle,
              selectedEmbeddedSubtitle == nil, nativeSubtitleSelection?.1 == nil else { return false }
        guard let track = primarySubtitleTrack(selectedExternalSubtitle) else { return false }
        if jellyfinPrimaryPGSClient(for: track) != nil { return true }
        if request.isEpisode { return remoteSubtitleTarget != nil }
        return track.savedFormat == .text
    }

    func clearTVExternalSubtitle() -> Bool {
        guard canClearTVExternalSubtitle else { return false }
        if selectedStreamedJellyfinEmbeddedPGS != nil, mediaTracks.canSelectEmbeddedSubtitle(nil) {
            selectEmbeddedSubtitle(nil)
            return true
        }
        if request.isEpisode { rememberEpisodeSubtitle(.off) }
        selectExternalSubtitle(nil)
        onActivity?()
        return true
    }
    #endif

    func turnPrimarySubtitlesOff() {
        #if MOONFIN_AETHER_COMPATIBILITY
        if downloadedCompatibilityPlayback != nil {
            selectExternalSubtitle(nil)
            return
        }
        #endif
        selectEmbeddedSubtitle(nil)
    }

    var subtitlePresentationSize: CGSize {
        #if MOONFIN_AETHER_COMPATIBILITY
        if let playback = downloadedCompatibilityPlayback { return playback.videoPresentationSize }
        #endif
        return player.currentItem?.presentationSize ?? .zero
    }

    #if os(iOS) || os(tvOS)
    var offersChapterlessAlbumTransport: Bool {
        offersCanonicalAlbumTransport && navigation.chapters.isEmpty
    }

    private var offersCanonicalAlbumTransport: Bool {
        isExactJellyfinMusicDirectPlay && hasCanonicalAlbumNavigation
    }

    private var hasCanonicalAlbumNavigation: Bool {
        navigationLoaded && navigation.canonicalChapterSourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame
            && navigationDuration != nil && !isLoading && !isFinished && prompt == nil
    }

    var hasInstalledChapterlessJellyfinAlbumStream: Bool {
        #if os(tvOS)
        return offersChapterlessAlbumTransport && verifiedTVAlbumChapterRead && request.maxStreamingBitrate == nil
        #else
        guard hasCanonicalAlbumNavigation, navigation.chapters.isEmpty, let stream,
              player.currentItem != nil, !player.isExternalPlaybackActive else { return false }
        return isExactJellyfinMusicDirectStream(stream)
        #endif
    }

    #if os(tvOS)
    var usesExactTVAlbumEncoder: Bool {
        guard let server, let stream, authorizesTVAlbumChapterRead() else { return false }
        return server.isCanonicalTVAlbumEncoder(stream)
    }

    var ownsTVAlbumEncoderRetirement: Bool { usesExactTVAlbumEncoder || isRetiringTVAlbumEncoder }

    private var offersTVEncodedAlbumTransport: Bool {
        usesExactTVAlbumEncoder && player.currentItem?.status == .readyToPlay
            && navigationLoaded && navigation.chapters.isEmpty
            && navigation.canonicalChapterSourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame
            && verifiedTVAlbumChapterRead && navigationDuration != nil && !isLoading && !isFinished && prompt == nil
    }

    var offersTVAlbumTransport: Bool {
        (offersCanonicalAlbumTransport && verifiedTVAlbumChapterRead) || offersTVEncodedAlbumTransport || isRetiringTVAlbumEncoder
    }

    var offersTVAlbumRepeat: Bool {
        isExactJellyfinMusicDirectPlay || offersTVEncodedAlbumTransport || isRetiringTVAlbumEncoder
    }

    var installedJellyfinMusicSourceIsDirectPlay: Bool? {
        guard !isLoading, !isFinished, player.currentItem != nil, let stream else { return nil }
        return isExactJellyfinMusicDirectStream(stream)
    }
    #endif

    var isExactJellyfinMusicDirectPlay: Bool {
        guard player.currentItem?.status == .readyToPlay, let stream else { return false }
        return isExactJellyfinMusicDirectStream(stream)
    }

    private func isExactJellyfinMusicDirectStream(_ stream: PlaybackServer.Stream) -> Bool {
        guard request.isAudio, !request.isAudiobook, !request.isLive, !startsPaused,
              request.serverKind == .jellyfin, request.localURL == nil, !request.authorization.isEmpty,
              let origin = request.serverURL, stream.method == "DirectPlay", !stream.usesServerEncoder, stream.liveStreamID == nil,
              let sourceID = stream.sourceID, !sourceID.isEmpty, stream.sessionID?.isEmpty == false,
              PlaybackHTTP.sameOrigin(origin, stream.url) else { return false }
        return sourceID.caseInsensitiveCompare(request.mediaSourceID ?? request.itemID) == .orderedSame
    }
    #endif

    var offersStreamingQuality: Bool {
        guard request.serverKind == .jellyfin || request.serverKind == .emby,
              !request.isAudio, request.localURL == nil, request.activeRecording == nil, !request.accessToken.isEmpty, !startsPaused,
              !isLoading, !isFinished, prompt == nil, player.currentItem != nil,
              let stream, stream.sourceID?.isEmpty == false, stream.sessionID?.isEmpty == false else { return false }
        if request.isLive {
            return canSwitchLiveChannel && !seeking && stream.liveStreamID?.isEmpty == false
                && stream.url.pathExtension.lowercased() == "m3u8"
        }
        return true
    }

    var secondarySubtitleTracks: [PlaybackSubtitleTrack] {
        #if os(iOS) || os(tvOS)
        if let stream, !stream.verifiedJellyfinHLSSecondarySubRip.isEmpty, secondarySubtitleScope != nil {
            return SecondarySubtitleRules.availableTracks(stream.verifiedJellyfinHLSSecondarySubRip, primary: selectedExternalSubtitle)
        }
        #endif
        let available = SecondarySubtitleRules.availableTracks(externalSubtitleTracks, primary: selectedExternalSubtitle)
        #if os(iOS)
        if request.isMovie, secondarySubtitleScope != nil {
            return exactSecondaryTextSidecars(in: available).filter { $0.localFile == nil }
        }
        #endif
        return available
    }

    var navigationPosition: Double { currentMediaTime }

    #if os(iOS)
    var offersGoogleCast: Bool {
        request.canOfferGoogleCast && !isLoading && !isFinished && prompt == nil && stream != nil
            && !player.isExternalPlaybackActive && !isCinemaPrerollPlaying && timeline.policy?.hasActions != true
    }

    var googleCastInput: (PlaybackRequest, Double) {
        var cast = request
        cast.mediaSourceID = stream?.sourceID ?? request.mediaSourceID
        cast.maxStreamingBitrate = streamingQuality.bitrate ?? request.maxStreamingBitrate
        return (cast, navigationPosition)
    }
    #endif

    var navigationDuration: Double? {
        #if MOONFIN_AETHER_COMPATIBILITY
        if let playback = compatibilityPlayback { return playback.duration }
        #endif
        let duration = timeline.duration ?? player.currentItem?.duration.seconds
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        return duration
    }

    var videoPlaybackSpeedOptions: [PlaybackVideoSpeed] {
        guard allowsVideoPlaybackSpeed, !isLoading, !isFinished, prompt == nil else { return [] }
        #if MOONFIN_AETHER_COMPATIBILITY
        if let playback = compatibilityPlayback {
            let duration = playback.engine.duration
            guard duration.isFinite, duration > 0 else { return [] }
            return PlaybackVideoSpeed.allCases.filter { $0.rawValue <= playback.engine.maxSupportedRate }
        }
        #endif
        return nativeVideoSpeedOptions
    }

    var offersVideoPlaybackSpeed: Bool { videoPlaybackSpeedOptions.count > 1 }

    private var allowsVideoPlaybackSpeed: Bool {
        !startsPaused && !request.isAudio && !request.isLive
    }

    var offersLocalPreviews: Bool {
        request.localURL != nil && !request.isAudio && navigationDuration != nil
    }

    var offersNavigation: Bool {
        #if MOONFIN_AETHER_COMPATIBILITY
        if compatibilityPlayback != nil { return false }
        #endif
        return !request.isLive && !isLoading && !isFinished && prompt == nil
            && (hasMultipleParts || !navigation.chapters.isEmpty || navigation.previewManifest != nil || offersLocalPreviews)
    }

    var hasNextAudioChapter: Bool {
        currentAudioChapter.flatMap { navigation.nextAudioChapter(after: $0.start) } != nil
    }

    var offersAudiobookControls: Bool {
        request.isAudio && (request.isAudiobook || (!confirmedMusicLibrary && currentAudioChapter != nil))
    }

    #if os(iOS)
    var musicPlaybackSpeedOptions: [PlaybackVideoSpeed] {
        guard !offersAudiobookControls, request.isAudio, let item = player.currentItem else { return [] }
        return PlaybackVideoSpeed.options(for: item, duration: audiobookPlaybackState.duration)
    }

    func setMusicPlaybackSpeed(_ speed: PlaybackVideoSpeed) {
        guard !seeking, musicPlaybackSpeedOptions.contains(speed) else { return }
        speed.apply(to: player)
        updateAudiobookPlaybackState(at: navigationPosition)
        onActivity?()
    }
    #endif

    var canSleepAtChapterEnd: Bool {
        AudiobookSleepTimer.chapterEnd(chapters: navigation.chapters, position: navigationPosition,
                                       runtime: navigationDuration) != nil
    }

    let request: PlaybackRequest
    private let startsPaused: Bool
    private let observesNextUp: Bool
    private let canCarryJellyfinNextUpTracks: () -> Bool
    private let canUseDownloadedJellyfinNextUp: () -> Bool
    private let videoSpeedSelection: PlaybackVideoSpeedSelection
    private let markerPreferences: PlaybackMarkerPreferences
    private let serverFactory: ServerFactory
    private let editLoader: EditLoader
    private let liveRecoveryTiming: LiveTVRecoveryTiming
    private let onPosition: ((Int64) -> Void)?
    private let onActivity: (() -> Void)?
    private let onCreditsSkipped: (() -> Void)?
    private let secondarySubtitleDefaults: UserDefaults?
    private let authorizesJellyfinSecondaryChoice: () -> Bool
    private let authorizesTVAlbumChapterRead: () -> Bool
    private let requiresExactTVAlbumRadioStop: () -> Bool

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var server: PlaybackServer?
    @ObservationIgnored private var stream: PlaybackServer.Stream?
    @ObservationIgnored private var timeline = PlaybackTimeline(policy: nil)
    @ObservationIgnored private var periodicObserver: Any?
    @ObservationIgnored private var boundaryObserver: Any?
    @ObservationIgnored private var notificationObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var speedDurationObservation: NSKeyValueObservation?
    @ObservationIgnored private var defaultSpeedObservation: NSKeyValueObservation?
    @ObservationIgnored private var liveTVSeekableObservation: NSKeyValueObservation?
    @ObservationIgnored private var liveRecovery = LiveTVRecoveryState()
    @ObservationIgnored private var liveRecoveryWatch: Task<Void, Never>?
    @ObservationIgnored private var liveRecoveryWork: Task<Void, Never>?
    @ObservationIgnored private var liveRecoveryOriginal: PlaybackServer.Stream?
    #if os(iOS)
    @ObservationIgnored private var jellyfinHLSReconnect: Task<Void, Never>?
    @ObservationIgnored private var jellyfinHLSReconnectDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var jellyfinHLSStablePlaybackSince: ContinuousClock.Instant?
    @ObservationIgnored private var jellyfinHLSWantsPlayback = false
    #endif
    @ObservationIgnored private var transportObservation: NSKeyValueObservation?
    @ObservationIgnored private var editsOriginalMute: Bool?
    @ObservationIgnored private var lastNonzeroPlaybackVolume: Float = 1
    @ObservationIgnored private var resumeAfterEdit = true
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var partTransitionTask: Task<Void, Never>?
    @ObservationIgnored private var lastObservedPlaybackTime: Double?
    @ObservationIgnored private var startedReporting = false
    @ObservationIgnored private var lastProgressReport: Date?
    @ObservationIgnored private var lastReportedPause: Bool?
    @ObservationIgnored private var lastPositionReport: Date?
    @ObservationIgnored private var canReportPosition = false
    @ObservationIgnored private var reportTask: Task<Bool, Never>?
    @ObservationIgnored private var markerTask: Task<Void, Never>?
    @ObservationIgnored private var automaticMarkerSeek: Task<Void, Never>?
    @ObservationIgnored private var markerState = PlaybackMarkerState()
    @ObservationIgnored private var navigationTask: Task<Void, Never>?
    @ObservationIgnored private var playbackInformationTask: Task<Void, Never>?
    @ObservationIgnored private var navigationClient: PlaybackNavigationClient?
    @ObservationIgnored private var navigationImageGenerator: AVAssetImageGenerator?
    @ObservationIgnored private var navigationResumeRate: Float?
    #if os(iOS)
    private struct PlexTimelineScrub {
        let id = UUID()
        let generation: Int
        let sessionID: String
        let sourceID: String
        let rate: Float
    }
    private struct JellyfinTimelineScrub {
        let id = UUID()
        let scope: UUID
        let item: AVPlayerItem
        var resumeRate: Float?
    }

    @ObservationIgnored private var plexTimelineScrub: PlexTimelineScrub?
    @ObservationIgnored private var jellyfinTimelineScrub: JellyfinTimelineScrub?
    @ObservationIgnored private var jellyfinTimelineScope: UUID?
    @ObservationIgnored private var jellyfinTimelineSheets: [(key: PlaybackPreviewImage, image: CGImage)] = []
    #endif

    private var hasTemporaryNavigationPause: Bool {
        #if os(iOS)
        if plexTimelineScrub != nil || jellyfinTimelineScrub?.resumeRate != nil { return true }
        #endif
        return navigationResumeRate != nil
    }
    @ObservationIgnored private var unpauseRewindPosition: Double?
    @ObservationIgnored private var audiobookSleepTimer = AudiobookSleepTimer()
    @ObservationIgnored private var audiobookSleepFinishedAt: Double?
    @ObservationIgnored private var subtitleLoad: Task<Void, Never>?
    @ObservationIgnored private var subtitleObserver: Any?
    private var subtitleCues: PlaybackSubtitleCues?
    @ObservationIgnored private var verifiedJellyfinHLSPrimarySubRip: PlaybackSubtitleTrack?
    @ObservationIgnored private var verifiedJellyfinDirectEpisodeText: PlaybackSubtitleTrack?
    @ObservationIgnored private var holdsJellyfinHLSReplacementSubtitle = false
    private var bitmapSubtitleCues: PGSSubtitleTimeline?
    @ObservationIgnored private let bitmapRenderer = PGSSubtitleRenderer()
    private(set) var subtitleBitmap: PGSSubtitleFrame?
    @ObservationIgnored private var secondarySubtitleLoad: Task<Void, Never>?
    @ObservationIgnored private var secondarySubtitleCues: PlaybackSubtitleCues?
    @ObservationIgnored private var nativeSubtitleSelection: (AVMediaSelectionGroup, AVMediaSelectionOption?)?
    @ObservationIgnored private var automaticMediaSelectionBeforeExplicitPlexSelection: Bool?
    @ObservationIgnored private var disablesAutomaticMediaSelectionForJellyfinStartupSubtitle = false
    @ObservationIgnored private var previousKeyboardSubtitle: Int?
    @ObservationIgnored private var recordedEpisodeTracks = PlaybackEpisodeTrackSelection()
    #if os(tvOS)
    @ObservationIgnored private var tvDirectJellyfinEpisodeStepAudio: PlaybackEpisodeTrackIdentity?
    @ObservationIgnored private var tvDirectJellyfinEpisodeStepEmbeddedText: PlaybackEpisodeTrackIdentity?
    #endif
    @ObservationIgnored private var finishedJellyfinPrimarySubtitle: PlaybackEpisodeTrackSelection.Subtitle?
    @ObservationIgnored private var finishedJellyfinEmbeddedTracks: PlaybackEpisodeTrackSelection?
    @ObservationIgnored private var finishedJellyfinHLSAudio: PlaybackEpisodeTrackIdentity?
    @ObservationIgnored private var finishedJellyfinHLSExternalSubRip: PlaybackEpisodeTrackIdentity?
    @ObservationIgnored private var finishedJellyfinDirectEpisodeText: (PlaybackEpisodeTrackSelection, JellyfinDirectEpisodeText)?
    @ObservationIgnored private(set) var finishedExactJellyfinMusicDirectPlay = false
    @ObservationIgnored private var finishedExactJellyfinEpisodeForOriginal = false
    @ObservationIgnored private(set) var finishedExactTVAlbumEncoder = false
    #if os(tvOS)
    private var isRetiringTVAlbumEncoder = false
    #endif
    #if os(iOS) || os(tvOS)
    @ObservationIgnored private var chosenJellyfinHLSAudio: (session: String, track: PlaybackEpisodeTrackIdentity, captionsOff: Bool)?
    #endif
    @ObservationIgnored private var pendingEpisodeTracks: PlaybackEpisodeTrackSelection?
    @ObservationIgnored private var pendingPlexEpisodeTracks: PlaybackEpisodeTrackSelection?
    @ObservationIgnored private var keepsDirectSplitPrimarySubtitlesOff = false
    @ObservationIgnored private var recordedCappedPlexAudio: PlaybackEpisodeTrackIdentity?
    @ObservationIgnored private var recordedCappedPlexSubtitle: PlaybackEpisodeTrackSelection.Subtitle?

    private var permitsEpisodeTrackScope: Bool {
        !startsPaused && request.isEpisode && !request.isAudio && !request.isLive && request.localURL == nil
            && request.episodeContext != nil && request.serverURL != nil && request.accountID != nil
            && !request.accessToken.isEmpty
    }

    private var permitsEpisodeTracks: Bool {
        permitsEpisodeTrackScope && (request.serverKind == .jellyfin || request.serverKind == .emby)
    }

    private func permitsPlexEpisodeTracks(for stream: PlaybackServer.Stream?) -> Bool {
        permitsEpisodeTrackScope && request.serverKind == .plex && request.deviceID?.isEmpty == false
            && stream?.method == "DirectPlay" && stream?.plexMedia?.parts.count == 1 && (stream?.plexPart?.id ?? 0) > 0
    }

    private func permitsDirectSplitSubtitleOff(for stream: PlaybackServer.Stream?) -> Bool {
        guard let required = request.requiredPlexDirectSplitEpisode, let child = stream?.verifiedSplitChild else { return false }
        return !child.isCapped && child.rendition == required
    }

    private func permitsCappedPlexSubtitleSelection(for stream: PlaybackServer.Stream?) -> Bool {
        #if os(iOS)
        permitsEpisodeTrackScope && request.serverKind == .plex && stream?.allowsCappedPlexSubtitleOff == true
        #else
        false
        #endif
    }

    private func plexEpisodeSubtitlePart(in stream: PlaybackServer.Stream?) -> PlexCatalog.Playable.Part? {
        guard permitsPlexEpisodeTracks(for: stream), let stream, let sourceID = stream.sourceID,
              stream.plexMedia?.sourceID == sourceID else { return nil }
        return stream.plexPart
    }

    private func plexEpisodeIdentity(of track: PlaybackSubtitleTrack) -> PlaybackEpisodeTrackIdentity? {
        let isCapped = permitsCappedPlexSubtitleSelection(for: stream)
        let part = isCapped ? stream?.plexPart : plexEpisodeSubtitlePart(in: stream)
        guard let part, let id = part.subtitles.first(where: { $0.track == track })?.serverID,
              PlexSubtitleStream.verifiedEpisodeSRT(id: id, in: part.subtitles) == track,
              let identity = track.episodeIdentity, !isCapped || !identity.isForced else { return nil }
        return identity
    }

    private var cappedPlexEpisodeSubtitle: PlaybackEpisodeTrackSelection.Subtitle? {
        if case let .plexEmbedded(identity) = recordedCappedPlexSubtitle,
           stream?.verifiedCappedPlexEmbeddedSubtitle == identity, selectedBurnedSubtitleID != nil,
           selectedExternalSubtitle == nil {
            return .plexEmbedded(identity)
        }
        guard permitsCappedPlexSubtitleSelection(for: stream), selectedEmbeddedSubtitle == nil,
              selectedBurnedSubtitleID == nil else { return nil }
        switch recordedCappedPlexSubtitle {
        case .off where selectedExternalSubtitle == nil:
            return .off
        case let .track(identity) where subtitleCues != nil
            && externalSubtitleTracks.first(where: { $0.id == selectedExternalSubtitle })?.episodeIdentity == identity:
            return .track(identity)
        default:
            return nil
        }
    }

    var episodeTrackSelection: PlaybackEpisodeTrackSelection {
        guard request.serverKind == .plex else {
            #if os(iOS)
            switch recordedEpisodeTracks.subtitle {
            case .jellyfinExternalPGS, .jellyfinEmbeddedPGS:
                return PlaybackEpisodeTrackSelection(audio: recordedEpisodeTracks.audio)
            default:
                break
            }
            #endif
            return recordedEpisodeTracks
        }
        guard permitsPlexEpisodeTracks(for: stream) else { return PlaybackEpisodeTrackSelection() }
        var carried = PlaybackEpisodeTrackSelection()
        if let recorded = recordedEpisodeTracks.audio,
           audioTracks.first(where: { $0.id == selectedAudioTrack })?.episodeIdentity == recorded {
            carried.audio = recorded
        }
        if recordedEpisodeTracks.subtitle == .off,
           selectedExternalSubtitle == nil, selectedEmbeddedSubtitle == nil, selectedBurnedSubtitleID == nil {
            carried.subtitle = .off
        } else if case let .track(identity) = recordedEpisodeTracks.subtitle, subtitleCues != nil,
                  externalSubtitleTracks.first(where: { $0.id == selectedExternalSubtitle })?.episodeIdentity == identity {
            carried.subtitle = .track(identity)
        } else if case let .plexEmbedded(identity) = recordedEpisodeTracks.subtitle,
                  selectedExternalSubtitle == nil, selectedBurnedSubtitleID == nil,
                  embeddedSubtitleTracks.first(where: { $0.id == selectedEmbeddedSubtitle })?.episodeIdentity == identity {
            carried.subtitle = .plexEmbedded(identity)
        }
        return carried
    }
    @ObservationIgnored private var segments: [PlaybackServer.Segment] = []
    @ObservationIgnored private var forceTranscoding = false
    @ObservationIgnored private var qualityOverride: StreamingQuality?
    @ObservationIgnored private var fallbackPosition: Double?
    @ObservationIgnored private var preparedMovieTracksAwaitingEdlChoice: PreparedItem?

    init(
        request: PlaybackRequest,
        onPosition: ((Int64) -> Void)? = nil,
        onActivity: (() -> Void)? = nil,
        onCreditsSkipped: (() -> Void)? = nil,
        startsPaused: Bool = false,
        observesNextUp: Bool = false,
        canCarryJellyfinNextUpTracks: @escaping () -> Bool = { false },
        canUseDownloadedJellyfinNextUp: @escaping () -> Bool = { false },
        videoSpeedSelection: PlaybackVideoSpeedSelection? = nil,
        serverFactory: @escaping ServerFactory = { PlaybackServer(request: $0, baseURL: $1) },
        editLoader: @escaping EditLoader = NativePlayerSession.fetchEdits,
        liveRecoveryTiming: LiveTVRecoveryTiming = LiveTVRecoveryTiming(),
        episodeTrackSelection: PlaybackEpisodeTrackSelection? = nil,
        secondarySubtitleDefaults: UserDefaults? = nil,
        authorizesJellyfinSecondaryChoice: @escaping () -> Bool = { false },
        authorizesTVAlbumChapterRead: @escaping () -> Bool = { false },
        requiresExactTVAlbumRadioStop: @escaping () -> Bool = { false }
    ) {
        self.request = request
        self.streamingQuality = request.isLive ? .automatic
            : (StreamingQuality.allCases.first { $0.bitrate == request.maxStreamingBitrate } ?? .automatic)
        self.onPosition = onPosition
        self.onActivity = onActivity
        self.onCreditsSkipped = onCreditsSkipped
        self.secondarySubtitleDefaults = secondarySubtitleDefaults
        self.authorizesJellyfinSecondaryChoice = authorizesJellyfinSecondaryChoice
        self.authorizesTVAlbumChapterRead = authorizesTVAlbumChapterRead
        self.requiresExactTVAlbumRadioStop = requiresExactTVAlbumRadioStop
        self.startsPaused = startsPaused
        self.observesNextUp = observesNextUp
        self.canCarryJellyfinNextUpTracks = canCarryJellyfinNextUpTracks
        self.canUseDownloadedJellyfinNextUp = canUseDownloadedJellyfinNextUp
        self.videoSpeedSelection = videoSpeedSelection ?? .shared
        markerPreferences = PlaybackMarkerPreferences(
            raw: UserDefaults.standard.string(forKey: PlaybackMarkerPreferences.storageKey) ?? PlaybackMarkerPreferences.defaultValue
        )
        self.serverFactory = serverFactory
        self.editLoader = editLoader
        self.liveRecoveryTiming = liveRecoveryTiming
        if let episodeTrackSelection, permitsEpisodeTracks {
            recordedEpisodeTracks = episodeTrackSelection
            pendingEpisodeTracks = episodeTrackSelection
        } else if permitsEpisodeTrackScope, request.serverKind == .plex, request.trackSelection?.isExplicit != true {
            pendingPlexEpisodeTracks = episodeTrackSelection
        }
    }

    func start(transcode: Bool = false) async {
        let initialTime = fallbackPosition ?? Double(max(0, request.resumeTicks)) / 10_000_000
        let activeSourceID = qualityOverride == nil ? nil : stream?.sourceID
        let subtitleDelay = primarySubtitleDelayMilliseconds
        stop()
        primarySubtitleDelayMilliseconds = subtitleDelay
        let attempt = generation
        forceTranscoding = transcode
        isLoading = true
        isFinished = false
        prompt = nil

        do {
            var resolved: PlaybackServer.Stream
            let resolvingServer: PlaybackServer?
            var preparedNativeItem: PreparedItem?
            let allowsMatroska = !transcode && allowsMatroskaNegotiation
            if let local = request.localURL {
                resolvingServer = nil
                let duration = request.runtimeTicks.map { Double($0) / 10_000_000 }
                resolved = PlaybackServer.Stream(
                    url: local, sourceID: nil, sessionID: nil, liveStreamID: nil, runtime: duration, method: "DirectPlay",
                    externalSubtitles: request.offlineSubtitles
                )
            } else if let baseURL = request.serverURL {
                #if os(iOS)
                var client = serverFactory(request, baseURL)
                client.allowsExternalJellyfinPGS = UIDevice.current.userInterfaceIdiom == .phone && !startsPaused
                #else
                let client = serverFactory(request, baseURL)
                #endif
                resolvingServer = client
                server = client
                if !transcode, activeSourceID == nil, qualityOverride == nil,
                   let nativePlayback = try await prepareNativeJellyfinStartup(using: client, attempt: attempt) {
                    resolved = nativePlayback.stream
                    preparedNativeItem = nativePlayback.item
                } else {
                    guard generation == attempt, !Task.isCancelled else { return }
                    resolved = try await client.resolve(forceTranscoding: transcode, initialTime: initialTime,
                                                        allowsMatroska: allowsMatroska, sourceID: activeSourceID, quality: qualityOverride)
                }
            } else {
                throw PlaybackFailure("The video does not have a playable source.")
            }

            guard generation == attempt, !Task.isCancelled else {
                if let resolvingServer { release(stream: resolved, from: resolvingServer) }
                return
            }
            stream = resolved
            hasMultipleParts = resolved.hasMultipleParts
            let policy: EdlPlaybackPolicy?
            do {
                policy = try await editLoader(request, resolved)
            } catch {
                guard generation == attempt, !Task.isCancelled else { return }
                isLoading = false
                #if os(iOS) || os(tvOS)
                let retainsAlternateOff = preparedNativeItem?.jellyfinNativeMovieSubtitleOff != nil
                    && request.trackSelection?.hasNativeAlternateJellyfinMovieTracks(parentID: request.itemID,
                                                                                    sourceID: request.mediaSourceID) == true
                if preparedNativeItem?.jellyfinNativeMovieSidecar != nil || preparedNativeItem?.jellyfinNativeMovieEmbeddedText != nil
                    || preparedNativeItem?.jellyfinNativeMovieAudio != nil || retainsAlternateOff {
                    preparedMovieTracksAwaitingEdlChoice = preparedNativeItem
                }
                #endif
                prompt = .edit(error.localizedDescription)
                return
            }

            guard generation == attempt, !Task.isCancelled else { return }
            let container = resolved.information?.container
            if allowsMatroska, policy?.hasActions == true, resolved.method == "DirectPlay",
               (container == "MKV" || container == "MATROSKA" || container == nil),
               let resolvingServer, let sourceID = resolved.sourceID {
                // Fetch playback for the same version before starting its edited AVKit session.
                let native = try await resolvingServer.resolve(initialTime: initialTime, sourceID: sourceID)
                guard generation == attempt, !Task.isCancelled else {
                    release(stream: native, from: resolvingServer)
                    return
                }
                release(stream: resolved, from: resolvingServer)
                resolved = native
                stream = native
                hasMultipleParts = native.hasMultipleParts
            }
            await install(stream: resolved, policy: policy, initialTime: initialTime, attempt: attempt,
                          preparedItem: preparedNativeItem, restoresSeriesPrimarySubtitle: true)
            restoreSecondarySubtitle(attempt: attempt)
        } catch {
            guard generation == attempt, !Task.isCancelled else { return }
            isLoading = false
            prompt = .playback(error.localizedDescription, canTranscode: canTranscode && !(error is JellyfinMovieTrackFailure))
        }
    }

    func playWithoutEdits() async {
        guard case .edit = prompt else { return }
        prompt = nil
        if player.currentItem != nil {
            timeline = PlaybackTimeline(policy: nil, offset: timeline.offset, duration: timeline.duration)
            removeBoundaryObserver()
            setEditMute(false)
            if resumeAfterEdit { player.play() }
            if !startedReporting && !canReportPosition {
                playbackStarted(at: currentMediaTime)
                loadMarkers(attempt: generation)
            }
        } else if let stream {
            let initialTime = fallbackPosition ?? Double(max(0, request.resumeTicks)) / 10_000_000
            let attempt = generation
            let prepared = preparedMovieTracksAwaitingEdlChoice
            preparedMovieTracksAwaitingEdlChoice = nil
            await install(stream: stream, policy: nil, initialTime: initialTime, attempt: attempt,
                          preparedItem: prepared, restoresSeriesPrimarySubtitle: true)
            restoreSecondarySubtitle(attempt: attempt)
        }
    }

    func skipMarker(_ expected: PlaybackServer.Segment? = nil) async {
        guard let marker, expected == nil || marker == expected else { return }
        #if os(iOS)
        if marker.range.contains(currentMediaTime) { reportCreditsSkip(marker) }
        #endif
        await seekFromNavigation(to: marker.skipTarget)
    }

    private func reportCreditsSkip(_ segment: PlaybackServer.Segment) {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        #endif
        guard request.serverKind == .jellyfin, segment.type.caseInsensitiveCompare("Outro") == .orderedSame else { return }
        onCreditsSkipped?()
    }

    #if MOONFIN_AETHER_COMPATIBILITY
    func startCompatibilityPlayback() async throws {
        guard canUseCompatibilityPlayback, let stream else { return }
        compatibilityAttempted = true
        let attempt = generation
        let position = request.localURL == nil ? fallbackPosition ?? currentMediaTime
            : Double(max(0, request.resumeTicks)) / 10_000_000
        let playback = try AetherCompatibilityPlayback()
        compatibilityPlayback = playback
        playback.engine.volume = player.isMuted ? 0 : player.volume
        removeItemObservers()
        playbackInformationTask?.cancel()
        navigationTask?.cancel()
        player.pause()
        replaceNativeItem(with: nil)
        prompt = nil
        isLoading = true

        // Open the existing provider stream or the authorized file without another PlaybackInfo session.
        let openTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard let self, self.generation == attempt, self.compatibilityPlayback === playback else { return }
            self.finishCompatibilityFailure(playback)
        }
        defer { openTimeout.cancel() }
        do {
            try await playback.open(url: stream.url, position: position)
        } catch {
            guard generation == attempt, compatibilityPlayback === playback else { throw CancellationError() }
            finishCompatibilityFailure(playback)
            throw error
        }
        guard generation == attempt, compatibilityPlayback === playback, !Task.isCancelled else {
            playback.engine.stop()
            if generation == attempt, compatibilityPlayback === playback { finishCompatibilityFailure(playback) }
            throw CancellationError()
        }
        if request.localURL != nil, request.downloadedMatroskaPlayback?.permits(request, url: stream.url) != true {
            finishCompatibilityFailure(playback)
            throw CancellationError()
        }
        if downloadedCompatibilityPlayback != nil,
           let initial = playback.prepareDownloadedSubtitles(externalSubtitleTracks) {
            selectExternalSubtitle(initial)
        }
        videoPlaybackSpeed = videoSpeedSelection.speed
        playback.engine.setRate(videoPlaybackSpeed.rawValue)
        compatibilityClock = Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(15)
            while !Task.isCancelled, let self, self.generation == attempt, self.compatibilityPlayback === playback,
                  !self.isFinished {
                playback.sample()
                if playback.hasFirstFrame, self.isLoading {
                    self.isLoading = false
                    if !self.startedReporting { self.playbackStarted(at: self.currentMediaTime) }
                }
                if playback.engine.state == .ended {
                    self.finish(at: self.currentMediaTime)
                    return
                }
                if case .error = playback.engine.state {
                    self.finishCompatibilityFailure(playback)
                    return
                }
                if self.isLoading, ContinuousClock.now >= deadline {
                    self.finishCompatibilityFailure(playback)
                    return
                }
                if !self.isLoading {
                    let time = self.currentMediaTime
                    if self.downloadedCompatibilityPlayback != nil { self.updateSubtitleText() }
                    self.updateNextUpWindow(at: time)
                    if self.canReportPosition, Date.now.timeIntervalSince(self.lastPositionReport ?? .distantPast) >= 2 {
                        self.reportPosition(time)
                    }
                    if self.startedReporting, Date.now.timeIntervalSince(self.lastProgressReport ?? .distantPast) >= 1 {
                        self.reportProgress(at: time)
                    }
                }
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
        }
    }

    func setCompatibilityPlaying(_ playing: Bool) {
        guard let playback = compatibilityPlayback else { return }
        if playing { playback.engine.play() }
        else { playback.engine.pause() }
        playback.sample()
        if startedReporting { reportProgress() }
        onActivity?()
    }

    private func finishCompatibilityFailure(_ playback: AetherCompatibilityPlayback) {
        fallbackPosition = currentMediaTime
        playback.engine.stop()
        compatibilityPlayback = nil
        isLoading = false
        prompt = .playback("Compatibility playback could not play this stream.", canTranscode: canTranscode)
    }
    #endif

    func togglePlayback() {
        #if MOONFIN_AETHER_COMPATIBILITY
        if let playback = compatibilityPlayback {
            setCompatibilityPlaying(playback.paused)
            return
        }
        #endif
        onActivity?()
        if player.timeControlStatus == .paused { player.play() }
        else { player.pause() }
    }

    func applyRemotePlayback(_ command: RemoteReceiverEvent.Transport) {
        let wantsPlayback: Bool
        switch command {
        case .pause: wantsPlayback = false
        case .resume: wantsPlayback = true
        case .toggle: wantsPlayback = isPaused
        default: return
        }
        #if MOONFIN_AETHER_COMPATIBILITY
        if compatibilityPlayback != nil {
            setCompatibilityPlaying(wantsPlayback)
            return
        }
        #endif
        if command == .toggle { onActivity?() }
        if wantsPlayback {
            unpauseRewindPosition = nil
            player.play()
        } else {
            player.pause()
        }
    }

    func seekRelative(by seconds: Double, reportsActivity: Bool = true, fencesMarkerPrompts: Bool = false) async {
        if request.isLive {
            await seekLiveTV(.skip(seconds))
        } else {
            let position = max(0, navigationPosition + seconds)
            await seekFromNavigation(to: min(position, navigationDuration ?? position), reportsActivity: reportsActivity,
                                     fencesMarkerPrompts: fencesMarkerPrompts)
        }
    }

    func changePlaybackVolume(by amount: Float) {
        player.volume = min(max(player.volume + amount, 0), 1)
        updateCompatibilityGain()
        onActivity?()
    }

    func togglePlaybackMute() {
        setUserPlaybackMute(!userPlaybackMuted)
        updateCompatibilityGain()
        onActivity?()
    }

    func applyRemoteVolume(_ command: RemotePlaybackVolume) {
        if player.volume > 0 { lastNonzeroPlaybackVolume = player.volume }
        switch command {
        case .set(let gain):
            setRemotePlaybackGain(gain)
        case .step(let direction):
            let current = userPlaybackMuted ? 0 : player.volume
            setRemotePlaybackGain(current + (direction > 0 ? 0.1 : -0.1))
        case .mute(let muted):
            setUserPlaybackMute(muted)
            if !muted && player.volume == 0 { player.volume = lastNonzeroPlaybackVolume }
        case .toggleMute:
            let muted = !userPlaybackMuted && player.volume > 0
            setUserPlaybackMute(muted)
            if !muted && player.volume == 0 { player.volume = lastNonzeroPlaybackVolume }
        }
        updateCompatibilityGain()
        if startedReporting { reportProgress() }
        onActivity?()
    }

    private func updateCompatibilityGain() {
        #if MOONFIN_AETHER_COMPATIBILITY
        compatibilityPlayback?.engine.volume = userPlaybackMuted ? 0 : player.volume
        #endif
    }

    private var userPlaybackMuted: Bool { editsOriginalMute ?? player.isMuted }

    private func setUserPlaybackMute(_ muted: Bool) {
        if editsOriginalMute != nil { editsOriginalMute = muted }
        else { player.isMuted = muted }
    }

    private func setRemotePlaybackGain(_ gain: Float) {
        player.volume = min(max(gain, 0), 1)
        setUserPlaybackMute(player.volume == 0)
    }

    func setVideoPlaybackSpeed(_ speed: PlaybackVideoSpeed) {
        guard !seeking, !hasTemporaryNavigationPause, videoPlaybackSpeedOptions.contains(speed),
              videoPlaybackSpeed != speed else { return }
        #if MOONFIN_AETHER_COMPATIBILITY
        if let playback = compatibilityPlayback {
            guard !playback.engine.isSeeking else { return }
            playback.engine.setRate(speed.rawValue)
        } else {
            speed.apply(to: player)
        }
        #else
        speed.apply(to: player)
        #endif
        videoPlaybackSpeed = speed
        videoSpeedSelection.speed = speed
        onActivity?()
    }

    @discardableResult
    func stepPlaybackSpeed(by direction: Int) -> Bool {
        guard !startsPaused, !request.isLive else { return false }
        if request.isAudio {
            guard let speed = PlaybackVideoSpeed.step(from: player.defaultRate, by: direction,
                                                      options: PlaybackVideoSpeed.allCases) else { return false }
            speed.apply(to: player)
            updateAudiobookPlaybackState(at: navigationPosition)
            onActivity?()
            return true
        }
        guard let speed = PlaybackVideoSpeed.step(from: videoPlaybackSpeed.rawValue, by: direction,
                                                  options: videoPlaybackSpeedOptions) else { return false }
        setVideoPlaybackSpeed(speed)
        return true
    }

    func setAudiobookSpeed(_ speed: Double) {
        guard offersAudiobookControls, let speed = AudiobookPlaybackSpeed.normalized(speed), audiobookSpeed != speed else { return }
        audiobookSpeed = speed
        player.defaultRate = Float(speed)
        if player.timeControlStatus != .paused { player.play() }
        onActivity?()
    }

    func beginAudiobookSleep(_ setting: AudiobookSleepTimer.Setting) {
        guard offersAudiobookControls, !isLoading, !isFinished else { return }
        audiobookSleepTimer.begin(setting, chapters: navigation.chapters, position: navigationPosition,
                                  runtime: navigationDuration, now: ContinuousClock().now, playing: player.timeControlStatus == .playing)
        publishAudiobookSleepStatus()
    }

    func setAudiobookSleepSuspended(_ suspended: Bool) {
        guard let setting = audiobookSleepTimer.setting else { return }
        let expired = audiobookSleepTimer.setSuspended(suspended, now: ContinuousClock().now, position: navigationPosition,
                                                        playing: player.timeControlStatus == .playing)
        publishAudiobookSleepStatus()
        if expired { pauseForExpiredAudiobookSleep(setting) }
    }

    func extendAudiobookSleep() {
        audiobookSleepTimer.extendDuration(by: .seconds(300))
        publishAudiobookSleepStatus()
    }

    func cancelAudiobookSleep() {
        audiobookSleepTimer.cancel()
        publishAudiobookSleepStatus()
    }

    #if os(tvOS)
    var canReplaceExpiredAudiobookSleep: Bool {
        guard case .duration? = expiredAudiobookSleep else { return false }
        return offersAudiobookControls && !isLoading && !isFinished && audiobookSleepFinishedAt == nil
            && player.currentItem != nil && player.timeControlStatus == .paused
    }

    func replaceExpiredAudiobookSleep(with setting: AudiobookSleepTimer.Setting) -> Bool {
        guard canReplaceExpiredAudiobookSleep else { return false }
        beginAudiobookSleep(setting)
        guard audiobookSleepStatus != nil else { return false }
        resolveExpiredAudiobookSleep(resume: true, restart: false)
        return true
    }
    #endif

    func resolveExpiredAudiobookSleep(resume: Bool, restart: Bool) {
        guard let setting = expiredAudiobookSleep else { return }
        expiredAudiobookSleep = nil
        let finishedAt = audiobookSleepFinishedAt
        audiobookSleepFinishedAt = nil
        guard resume else { return }
        if let finishedAt {
            finish(at: finishedAt)
        } else {
            if restart { beginAudiobookSleep(setting) }
            player.play()
        }
        onActivity?()
    }

    @discardableResult
    private func updateAudiobookSleep(position: Double, playing: Bool, reachedEnd: Bool = false) -> Bool {
        guard let setting = audiobookSleepTimer.setting else { return false }
        let expired = audiobookSleepTimer.update(now: ContinuousClock().now, position: position,
                                                 playing: playing, reachedEnd: reachedEnd)
        publishAudiobookSleepStatus()
        if expired { pauseForExpiredAudiobookSleep(setting) }
        return expired
    }

    private func publishAudiobookSleepStatus() {
        let status = audiobookSleepTimer.status
        if audiobookSleepStatus != status { audiobookSleepStatus = status }
    }

    private func pauseForExpiredAudiobookSleep(_ setting: AudiobookSleepTimer.Setting) {
        expiredAudiobookSleep = setting
        player.pause()
        let position = currentMediaTime
        updateAudiobookPlaybackState(at: position)
        if canReportPosition { reportPosition(position) }
        if startedReporting { reportProgress() }
    }

    func toggleExternalSubtitles() {
        if let current = selectedExternalSubtitle {
            previousKeyboardSubtitle = current
            selectExternalSubtitle(nil)
            if let item = player.currentItem { mediaTracks.synchronizeSelection(for: item) }
            rememberEpisodeSubtitle(selectedEmbeddedSubtitle == nil ? .off : nil)
        } else {
            let previous = externalSubtitleTracks.first { $0.id == previousKeyboardSubtitle }
            if let track = previous ?? externalSubtitleTracks.first { selectExternalSubtitle(track.id, explicitly: true) }
        }
        onActivity?()
    }

    /// Reports whether the current native player item completed the seek.
    @discardableResult
    func seekFromNavigation(to position: Double, reportsActivity: Bool = true, fencesMarkerPrompts: Bool = false) async -> Bool {
        guard !request.isLive, !seeking, !isFinished, prompt == nil,
              position.isFinite, position >= 0 else { return false }
        unpauseRewindPosition = nil
        if reportsActivity, request.supportsTimedNextUpPreview || verifiedPlexNextUpFile != nil || verifiedPlexNextUpSplitChild != nil {
            nextUpWindow = .outside
        }
        #if MOONFIN_AETHER_COMPATIBILITY
        if let playback = compatibilityPlayback {
            let attempt = generation
            await playback.engine.seek(toSourceTime: position)
            guard attempt == generation, compatibilityPlayback === playback else { return false }
            playback.sample()
            if request.localURL != nil {
                updateSubtitleText()
                if canReportPosition { reportPosition(currentMediaTime) }
            }
            if startedReporting { reportProgress() }
            if reportsActivity { onActivity?() }
            return false
        }
        #endif
        guard player.currentItem != nil else { return false }
        let quietlySeeks: Bool
        #if os(iOS)
        if fencesMarkerPrompts, request.isEpisode || request.jellyfinOfflineMarkers != nil,
           supportsJellyfinAdditionalMarkers, let item = player.currentItem {
            markerSeekFence = (ObjectIdentifier(item), ContinuousClock.now + Self.markerSeekQuietInterval)
            marker = nil
            nextUpWindow = .outside
            automaticCreditsLandedItem = nil
            manualMarkerSeekID = UUID()
            quietlySeeks = true
        } else {
            quietlySeeks = false
        }
        #else
        quietlySeeks = false
        #endif
        if reportsActivity { onActivity?() }
        let target = timeline.resolve(mediaTime: position)
        if !target.isFinished, let stream, let parts = stream.plexMedia {
            let index = parts.partIndex(at: position)
            if index != stream.partIndex {
                let shouldResume = player.timeControlStatus != .paused
                await changePart(to: index, at: position, autoplay: shouldResume)
                return false
            }
        }
        return await seek(to: target, fencesMarkerPrompts: quietlySeeks)
    }

    #if os(iOS) || os(tvOS)
    var offersVideoSteps: Bool {
        navigationLoaded && !isLoading && !isFinished && prompt == nil && player.currentItem?.status == .readyToPlay
    }

    var canStepVideo: Bool { offersVideoSteps && !seeking }
    #endif

    #if os(iOS) || os(tvOS)
    var hasExactJellyfinEpisodeChapters: Bool {
        guard let stream, let base = request.serverURL, PlaybackHTTP.sameOrigin(base, stream.url),
              stream.sourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame else { return false }
        return navigation.canonicalChapterSourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame
    }

    func retireJellyfinPlaybackForEpisodeStep(usesDownloadedOriginal: Bool = false) async -> JellyfinQueueRetirement {
        #if os(iOS)
        if usesDownloadedOriginal, request.isEpisode, request.localURL != nil, request.serverURL == nil,
           request.serverKind == .jellyfin, canStepVideo {
            stop()
            return .stopped
        }
        #endif
        return await retireJellyfinQueuePlayback(requiresAcceptedEncoderRelease: true)
    }

    func jellyfinEpisodeStepIntent() -> JellyfinEpisodeStepIntent {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return .direct(PlaybackEpisodeTrackSelection()) }
        #endif
        if permitsEpisodeTracks, hasExactJellyfinEpisodeChapters,
           startedReporting, streamingQuality == .automatic, qualityOverride == nil, !forceTranscoding,
           request.maxStreamingBitrate == nil, request.trackSelection?.subtitles == .off,
           let stream, let item = player.currentItem, let server,
           let menu = server.cleanJellyfinHLSEpisodeStepMenu(in: stream) {
            func exactAudio(_ identity: PlaybackEpisodeTrackIdentity) -> PlaybackEpisodeTrackIdentity? {
                guard let track = JellyfinSeriesAudioChoices.match(identity, in: menu.tracks),
                      let descriptor = JellyfinMovieNativeAudio(track), descriptor.index == menu.selected,
                      descriptor.hasUniqueNativeLanguage(in: menu.tracks) else { return nil }
                return descriptor.identity
            }
            mediaTracks.synchronizeSelection(for: item)
            let inheritedAudio = request.trackSelection?.jellyfinEpisodeStepHLS?.audio?.identity
            if selectedEmbeddedSubtitle == nil, selectedSecondaryExternalSubtitle == nil, selectedBurnedSubtitleID == nil,
               case .embeddedPGS(let bitmap) = activeJellyfinHLSAudioSubtitle(in: stream),
               selectedStreamedJellyfinEmbeddedPGS == bitmap.id, authorizedSecondaryChoiceScope(for: stream) != nil,
               let identity = JellyfinEpisodeStepStartup.embeddedPGSIdentity(bitmap),
               JellyfinEpisodeStepStartup.exactHLSPrimaryPGS(identity, in: stream.information?.subtitles ?? []) == bitmap {
                let chosen = activeJellyfinHLSAudioForHandoff(retaining: .embeddedPGS)
                return .hls(audio: (chosen ?? inheritedAudio).flatMap(exactAudio), primarySubtitle: .embeddedPGS(identity))
            }
            if selectedEmbeddedSubtitle == nil, selectedSecondaryExternalSubtitle == nil, selectedBurnedSubtitleID == nil,
               let sidecar = verifiedJellyfinHLSPrimarySubRip,
               case .externalSubRip(let loaded) = activeJellyfinHLSAudioSubtitle(in: stream), loaded == sidecar,
               let identity = sidecar.episodeIdentity, recordedEpisodeTracks.subtitle == .track(identity),
               jellyfinHLSPrimarySubRipScope(for: sidecar) != nil,
               JellyfinEpisodeStepStartup.exactHLSPrimarySubRip(
                identity, in: stream.externalSubtitles, provider: stream.information?.subtitles ?? []
               ) == sidecar {
                let chosen = activeJellyfinHLSAudioForHandoff(retaining: .externalSubRip)
                return .hls(audio: (chosen ?? inheritedAudio).flatMap(exactAudio), primarySubtitle: .externalSubRip(identity))
            }
            if let chosen = activeJellyfinHLSAudioForHandoff() {
                return .hls(audio: exactAudio(chosen))
            }
            if let startup = request.trackSelection?.jellyfinEpisodeStepHLS,
               server.matchesJellyfinHLSEpisodeStep(startup, in: stream) {
                mediaTracks.synchronizeSelection(for: item)
                if selectedEmbeddedSubtitle == nil, selectedSecondaryExternalSubtitle == nil,
                   selectedExternalSubtitle == nil, selectedBurnedSubtitleID == nil {
                    return .hls(audio: startup.audio?.identity)
                }
            }
        }
        let direct = directJellyfinEpisodeStepTrackSelection()
        #if os(iOS)
        if direct.subtitle == nil, startedReporting, let stream, hasExactJellyfinEpisodeChapters,
           let track = verifiedJellyfinDirectEpisodeText, selectedExternalSubtitle == track.id,
           selectedEmbeddedSubtitle == nil, selectedSecondaryExternalSubtitle == nil, selectedBurnedSubtitleID == nil,
           let cues = subtitleCues, !cues.isEmpty,
           let choice = JellyfinDirectEpisodeText(track), jellyfinDirectEpisodeTextScope(for: track, in: stream) != nil {
            return .direct(direct, externalText: choice)
        }
        #endif
        return .direct(direct)
    }

    func directJellyfinEpisodeStepTrackSelection() -> PlaybackEpisodeTrackSelection {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return PlaybackEpisodeTrackSelection() }
        #endif
        guard startedReporting, permitsEpisodeTracks, request.serverKind == .jellyfin, let stream, hasExactJellyfinEpisodeChapters,
              PlaybackEpisodeTrackSelection.matchesCanonicalJellyfinDirectOffer(stream, itemID: request.itemID),
              let item = player.currentItem else { return PlaybackEpisodeTrackSelection() }
        mediaTracks.synchronizeSelection(for: item)
        var selection = PlaybackEpisodeTrackSelection()
        #if os(tvOS)
        let audio = tvDirectJellyfinEpisodeStepAudio
        let embeddedText = tvDirectJellyfinEpisodeStepEmbeddedText
        #else
        let audio = recordedEpisodeTracks.audio
        let embeddedText: PlaybackEpisodeTrackIdentity? = nil
        #endif
        if let recorded = audio,
           audioTracks.first(where: { $0.id == selectedAudioTrack })?.episodeIdentity == recorded,
           let tracks = stream.information?.audio, let track = JellyfinSeriesAudioChoices.match(recorded, in: tracks),
           let descriptor = JellyfinMovieNativeAudio(track), descriptor.hasUniqueNativeLanguage(in: tracks) {
            selection.audio = descriptor.identity
        }
        switch activeJellyfinPrimarySubtitleForHandoff(includingIPhoneExternalPGS: false, carriedStepEmbeddedText: embeddedText) {
        case .off:
            selection.subtitle = .off
        case .track(let identity) where selectedExternalSubtitle == nil:
            let nativeMatches = embeddedSubtitleTracks.filter {
                $0.episodeIdentity?.language == identity.language && $0.episodeIdentity?.isForced == identity.isForced
            }
            if let selectedEmbeddedSubtitle, nativeMatches.map(\.id) == [selectedEmbeddedSubtitle],
               let caption = JellyfinSeriesPrimarySubtitleChoices.exactEpisodeStepEmbeddedText(
                identity, in: stream.information?.subtitles ?? []
               ) {
                selection.subtitle = .track(caption.identity)
            }
        default:
            break
        }
        return selection
    }
    #endif

    #if os(tvOS)
    var tvPlaybackChapters: [TVPlaybackChapter] {
        guard stream?.url.pathExtension.lowercased() == "m3u8" else { return [] }
        return verifiedTVPlaybackChapters
    }

    private var verifiedTVPlaybackChapters: [TVPlaybackChapter] {
        guard offersVideoSteps, let sourceID = stream?.sourceID,
              navigation.verifiedChapterSourceID?.caseInsensitiveCompare(sourceID) == .orderedSame else { return [] }
        return selectableTVChapters(navigation.chapters)
    }

    private func selectableTVChapters(_ chapters: [PlaybackChapter]) -> [TVPlaybackChapter] {
        chapters.enumerated().compactMap { index, chapter in
            let target = timeline.resolve(mediaTime: chapter.start)
            let nextStart = index + 1 < chapters.count ? chapters[index + 1].start : nil
            guard !target.isFinished, nextStart.map({ target.mediaTime < $0 }) ?? true else { return nil }
            return TVPlaybackChapter(title: chapter.title, sourceTime: chapter.start)
        }
    }

    var tvChapterPreviews: [TVPlaybackChapterPreview] {
        guard let stream else { return [] }
        if PlaybackNavigationClient.matchesTVAlternateChapterStream(stream, request: request) {
            return tvAlternateChapterPreviews
        }
        guard supportsTVChapterArtwork(for: stream), !navigation.chapterArtwork.isEmpty else { return [] }
        let artwork = Dictionary(uniqueKeysWithValues: navigation.chapterArtwork.map { ($0.start, $0) })
        return verifiedTVPlaybackChapters.compactMap { chapter in
            artwork[chapter.sourceTime].map { TVPlaybackChapterPreview(chapter: chapter, artwork: $0) }
        }
    }

    private var tvAlternateChapterPreviews: [TVPlaybackChapterPreview] {
        guard offersVideoSteps else { return [] }
        let byTime = Dictionary(tvAlternateEditionChapters.map { (Double($0.startTicks) / 10_000_000, $0) },
                                uniquingKeysWith: { first, _ in first })
        let chapters = byTime.sorted { $0.key < $1.key }.map { PlaybackChapter(title: $0.value.title, start: $0.key) }
        return selectableTVChapters(chapters).compactMap { chapter in
            guard let editionChapter = byTime[chapter.sourceTime], let owner = editionChapter.verifiedArtworkItemID,
                  let tag = editionChapter.imageTag, !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let picture = PlaybackChapterArtwork(index: editionChapter.imageIndex, start: chapter.sourceTime, tag: tag)
            return TVPlaybackChapterPreview(chapter: chapter, artwork: picture, alternateEditionID: owner)
        }
    }

    func loadTVChapterPreview(_ preview: TVPlaybackChapterPreview, on item: AVPlayerItem) async -> CGImage? {
        guard player.currentItem === item, tvChapterPreviews.contains(preview),
              let request = navigationClient?.chapterArtworkRequest(preview.artwork,
                                                                    alternateEditionID: preview.alternateEditionID) else { return nil }
        let image = await PlaybackNavigationImages.indexedJPEG(request)
        guard !Task.isCancelled, player.currentItem === item, tvChapterPreviews.contains(preview) else { return nil }
        return image
    }

    func selectTVChapter(_ chapter: TVPlaybackChapter, on item: AVPlayerItem) async {
        guard player.currentItem === item,
              tvPlaybackChapters.contains(chapter) || tvChapterPreviews.contains(where: { $0.chapter == chapter }) else { return }
        await seekFromNavigation(to: chapter.sourceTime)
    }

    private func supportsTVChapterArtwork(for stream: PlaybackServer.Stream) -> Bool {
        guard request.serverKind == .jellyfin, !request.isAudio, request.cinemaPreroll == nil else { return false }
        return stream.url.pathExtension.lowercased() == "m3u8"
            || (stream.method == "DirectPlay" && !stream.usesServerEncoder
                && stream.sourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame)
    }
    #endif

    @discardableResult
    func skipAudioChapter(forward: Bool) async -> Bool {
        guard request.isAudio, offersNavigation, !seeking, player.currentItem != nil else { return false }
        let position = navigationPosition
        let chapter = forward ? navigation.nextAudioChapter(after: position) : navigation.previousAudioChapter(at: position)
        guard let chapter else { return false }
        await seekFromNavigation(to: chapter.start)
        return true
    }

    func seekLiveTV(_ action: LiveTVSeekAction) async {
        guard request.isLive, !isLoading, !seeking, !isFinished, prompt == nil,
              let item = player.currentItem, let window = liveTVWindow(for: item),
              let target = window.target(for: action, from: currentTime) else { return }

        onActivity?()
        let resume: Bool
        if case .live = action { resume = true } else { resume = false }
        _ = await seekLiveTV(to: target, in: item, resume: resume)
    }

    private func seekLiveTV(to target: Double, in item: AVPlayerItem, resume: Bool, timeout: Duration? = nil) async -> Bool {
        let attempt = generation
        seeking = true
        isSeekingLiveTV = true
        updateSubtitleText()
        let deadline = timeout.map { duration in
            Task { [weak item] in
                do { try await Task.sleep(for: duration) } catch { return }
                item?.cancelPendingSeeks()
            }
        }
        defer { deadline?.cancel() }
        let landed = await player.seek(to: Self.cmTime(target), toleranceBefore: .zero, toleranceAfter: .zero)
        guard generation == attempt, player.currentItem === item else { return false }

        seeking = false
        isSeekingLiveTV = false
        guard !Task.isCancelled else {
            refreshLiveTVTimeShift()
            return false
        }
        if resume { player.play() }
        if landed {
            lastObservedPlaybackTime = currentTime
            timeChanged(afterSeek: true)
        } else {
            // The live manifest can advance between choosing a time and the actual seek.
            // Leave the current stream running if that timestamp is no longer available.
            refreshLiveTVTimeShift()
            updateSubtitleText()
        }
        return landed
    }

    private func liveTVWindow(for item: AVPlayerItem) -> LiveTVSeekWindow? {
        guard item.status == .readyToPlay else { return nil }
        return LiveTVSeekWindow(ranges: item.seekableTimeRanges.map(\.timeRangeValue))
    }

    private func refreshLiveTVTimeShift() {
        let state: LiveTVTimeShiftState?
        if request.isLive, !isLoading, !isFinished, prompt == nil, let item = player.currentItem,
           let window = liveTVWindow(for: item) {
            state = LiveTVTimeShiftState(window: window, position: currentTime)
        } else {
            state = nil
        }
        if liveTVTimeShift != state { liveTVTimeShift = state }
    }

    var isReadyForSyncPlay: Bool { !isLoading && !seeking && player.currentItem?.status == .readyToPlay }

    #if os(iOS)
    var isExactJellyfinSyncPlayOriginal: Bool {
        guard startsPaused, startedReporting, player.currentItem?.status == .readyToPlay, !isFinished, prompt == nil,
              request.serverKind == .jellyfin, !request.isAudio, !request.isLive, !request.usesJellyfinEDL,
              request.localURL == nil, let origin = request.serverURL, !request.authorization.isEmpty,
              let stream, stream.method == "DirectPlay", !stream.usesServerEncoder, stream.liveStreamID == nil,
              stream.sourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame,
              stream.sessionID?.isEmpty == false else { return false }
        return PlaybackHTTP.sameOrigin(origin, stream.url)
    }
    #endif

    var resolvedPlaySessionID: String? { stream?.sessionID }

    func applyWatchPartyPosition(_ position: Double, playing: Bool, tolerance: Double) async {
        guard let item = player.currentItem, !isFinished, prompt == nil, position.isFinite else { return }
        if !playing { player.pause() }
        if abs(position - navigationPosition) > tolerance {
            await seek(to: timeline.resolve(mediaTime: max(0, position)), autoplay: false)
        }
        if playing, player.currentItem === item, !isFinished, !Task.isCancelled, prompt == nil {
            player.playImmediately(atRate: 1)
        }
    }

    func applySyncPlay(_ command: SyncPlayCommand, serverOffset: TimeInterval) async {
        guard let item = player.currentItem, !isFinished else { return }
        let position = command.targetPosition(at: .now, serverOffset: serverOffset)
        if command.kind != .unpause { player.pause() }
        if abs(position - navigationPosition) > 0.15 {
            await seek(to: timeline.resolve(mediaTime: position), autoplay: false)
        }
        if command.kind == .unpause, player.currentItem === item, !isFinished, prompt == nil {
            player.playImmediately(atRate: 1)
        }
    }

    func pauseForNavigation(when shouldPause: Bool = true) {
        onActivity?()
        guard shouldPause, player.timeControlStatus != .paused else { return }
        navigationResumeRate = player.rate > 0 ? player.rate : player.defaultRate
        player.pause()
    }

    func resumeAfterNavigation() {
        guard let rate = navigationResumeRate else { return }
        navigationResumeRate = nil
        unpauseRewindPosition = nil
        if !isFinished, prompt == nil, expiredAudiobookSleep == nil { player.playImmediately(atRate: rate) }
    }

    func selectAudioTrack(_ id: NativeMediaTrack.ID) {
        if permitsEpisodeTracks, let track = audioTracks.first(where: { $0.id == id }) {
            pendingEpisodeTracks?.audio = nil
            recordedEpisodeTracks.audio = track.episodeIdentity
        }
        mediaTracks.selectAudioTrack(id)
        if permitsPlexEpisodeTracks(for: stream), selectedAudioTrack == id {
            recordedEpisodeTracks.audio = audioTracks.first(where: { $0.id == id })?.episodeIdentity
        }
        onActivity?()
    }

    func selectEmbeddedSubtitle(_ id: NativeMediaTrack.ID?) {
        guard mediaTracks.canSelectEmbeddedSubtitle(id) else { return }
        let replacesCarriedSplitOff = keepsDirectSplitPrimarySubtitlesOff && id != nil
        let identity = embeddedSubtitleTracks.first { $0.id == id }?.episodeIdentity
        let exactPlexIdentity: PlaybackEpisodeTrackIdentity? = if let identity, let part = plexEpisodeSubtitlePart(in: stream),
            PlexSubtitleStream.matchingEpisodeEmbedded(identity, in: part) != nil {
            identity
        } else {
            nil
        }
        rememberEpisodeSubtitle(id == nil ? .off : identity.map(PlaybackEpisodeTrackSelection.Subtitle.track))
        selectExternalSubtitle(nil)
        if let id, replacesCarriedSplitOff || exactPlexIdentity != nil {
            let playingItem = identity?.isForced != true && player.timeControlStatus == .playing ? player.currentItem : nil
            let applied = applyExplicitPlexEmbeddedSelection {
                mediaTracks.selectEmbeddedSubtitle(id)
                return selectedEmbeddedSubtitle == id
            }
            if applied {
                if let exactPlexIdentity { recordedEpisodeTracks.subtitle = .plexEmbedded(exactPlexIdentity) }
                refreshPlayingPlexCaption(in: playingItem)
            }
        } else {
            mediaTracks.selectEmbeddedSubtitle(id)
        }
        onActivity?()
    }

    private func refreshPlayingPlexCaption(in item: AVPlayerItem?) {
        guard let item, item === player.currentItem, item.status == .readyToPlay,
              let scheme = stream?.url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              !isLoading, !isFinished, prompt == nil, !seeking, !hasTemporaryNavigationPause else { return }
        let position = item.currentTime()
        guard position.seconds.isFinite, position.seconds >= 0 else { return }
        // Progressive MOV_TEXT can commit a selection before priming its output at the current time.
        item.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
    }

    func selectExternalSubtitle(_ trackID: Int?, explicitly: Bool = false, onSelected: (() -> Void)? = nil) {
        selectExternalSubtitle(trackID, mode: explicitly ? .explicit : .automatic, onSelected: onSelected)
    }

    private enum ExternalSubtitleSelection {
        case automatic, explicit, streamedJellyfinBitmap, plexEpisode(fallback: Int?)
    }

    private enum PrimaryExternalSubtitle {
        case text(PlaybackSubtitleCues)
        case bitmap(PGSSubtitleTimeline)
    }

    private func selectExternalSubtitle(_ trackID: Int?, mode: ExternalSubtitleSelection, onSelected: (() -> Void)? = nil) {
        guard !holdsJellyfinHLSReplacementSubtitle else { return }
        if trackID != nil, selectedBurnedSubtitleID != nil { return }
        subtitleLoad?.cancel()
        subtitleLoad = nil
        subtitleError = nil
        selectedExternalSubtitle = nil
        setExternalSubtitle(nil)
        if let (group, option) = nativeSubtitleSelection {
            nativeSubtitleSelection = nil
            player.currentItem?.select(option, in: group)
        }
        guard let trackID, let track = primarySubtitleTrack(trackID) else { return }
        #if MOONFIN_AETHER_COMPATIBILITY
        if let playback = downloadedCompatibilityPlayback {
            selectSavedCompatibilitySubtitle(track, for: playback)
            return
        }
        #endif
        guard let playerItem = player.currentItem else { return }

        if case .explicit = mode {
            #if os(iOS)
            let subtitle = track.isExternalPGSSidecar
                ? track.episodeIdentity.map(PlaybackEpisodeTrackSelection.Subtitle.jellyfinExternalPGS)
                : track.episodeIdentity.map(PlaybackEpisodeTrackSelection.Subtitle.track)
            #else
            let subtitle = track.episodeIdentity.map(PlaybackEpisodeTrackSelection.Subtitle.track)
            #endif
            rememberEpisodeSubtitle(subtitle)
        }
        let plexEpisodeIdentity: PlaybackEpisodeTrackIdentity?
        switch mode {
        case .automatic, .streamedJellyfinBitmap: plexEpisodeIdentity = nil
        case .explicit, .plexEpisode: plexEpisodeIdentity = self.plexEpisodeIdentity(of: track)
        }
        let keepsNativeSubtitlesOff = plexEpisodeIdentity != nil && permitsCappedPlexSubtitleSelection(for: stream)
        let exactSubRipScope = jellyfinHLSPrimarySubRipScope(for: track)
        let exactDirectTextScope: JellyfinSecondarySubtitleChoices.Scope? = if case .explicit = mode, let stream {
            jellyfinDirectEpisodeTextScope(for: track, in: stream)
        } else { nil }
        if selectedSecondaryExternalSubtitle == trackID { selectSecondaryExternalSubtitle(nil) }
        selectedExternalSubtitle = trackID
        let attempt = generation
        subtitleLoad = Task {
            do {
                guard generation == attempt, player.currentItem === playerItem, !Task.isCancelled else { return }
                let isCarriedPlexSRT = if case .plexEpisode = mode { true } else { false }
                let content: PrimaryExternalSubtitle
                if request.localURL != nil, let file = track.localFile,
                   track.savedFormat != .pgs || request.serverKind == .jellyfin {
                    content = try await loadSavedExternalSubtitle(track, from: file)
                } else if track.savedFormat == .pgs {
                    guard let client = jellyfinPrimaryPGSClient(for: track) else {
                        throw PlaybackFailure("The selected subtitle is unavailable.")
                    }
                    content = .bitmap(try await client.loadPGS(trackID: track.id))
                } else if let exactTextScope = exactSubRipScope ?? exactDirectTextScope {
                    let client = PlaybackSubtitleClient(baseURL: exactTextScope.serverURL, authorization: request.authorization,
                                                        itemID: exactTextScope.itemID, mediaSourceID: exactTextScope.sourceID)
                    content = .text(try await client.loadExactText(trackID: track.id))
                } else {
                    content = .text(try await loadExternalSubtitle(track, verifiedPlexSidecar: isCarriedPlexSRT || keepsNativeSubtitlesOff))
                }
                let group: AVMediaSelectionGroup?
                if keepsNativeSubtitlesOff || exactDirectTextScope != nil {
                    group = try await playerItem.asset.loadMediaSelectionGroup(for: .legible)
                } else {
                    group = try? await playerItem.asset.loadMediaSelectionGroup(for: .legible)
                }
                guard generation == attempt, player.currentItem === playerItem, !Task.isCancelled else { return }
                if let exactSubRipScope, jellyfinHLSPrimarySubRipScope(for: track) != exactSubRipScope {
                    selectedExternalSubtitle = nil
                    return
                }
                if let exactDirectTextScope {
                    guard let stream, jellyfinDirectEpisodeTextScope(for: track, in: stream) == exactDirectTextScope else {
                        selectedExternalSubtitle = nil
                        return
                    }
                    guard group?.allowsEmptySelection != false else {
                        throw PlaybackFailure("The selected subtitle is unavailable.")
                    }
                }
                if keepsNativeSubtitlesOff, let plexEpisodeIdentity {
                    guard group?.allowsEmptySelection != false else {
                        throw PlaybackFailure(String(localized: "This Plex stream can’t turn off native subtitles."))
                    }
                    recordedCappedPlexSubtitle = .track(plexEpisodeIdentity)
                    useExplicitPlexMediaSelection()
                }
                if let group, group.allowsEmptySelection {
                    nativeSubtitleSelection = (group, playerItem.currentMediaSelection.selectedMediaOption(in: group))
                    playerItem.select(nil, in: group)
                }
                applyExternalSubtitle(content)
                if exactSubRipScope != nil { verifiedJellyfinHLSPrimarySubRip = track }
                if exactDirectTextScope != nil,
                   group.map({ playerItem.currentMediaSelection.selectedMediaOption(in: $0) == nil }) != false {
                    verifiedJellyfinDirectEpisodeText = track
                }
                if let plexEpisodeIdentity, !keepsNativeSubtitlesOff {
                    recordedEpisodeTracks.subtitle = .track(plexEpisodeIdentity)
                }
                onSelected?()
            } catch {
                guard generation == attempt, player.currentItem === playerItem, !Task.isCancelled else { return }
                selectedExternalSubtitle = nil
                if case .streamedJellyfinBitmap = mode, case .http(404)? = error as? MediaServerError {
                    // A missing extract can use the established burn-in path for this exact source.
                    subtitleLoad = nil
                    do {
                        try await switchBurnedSubtitle(trackID)
                    } catch is CancellationError {
                        return
                    } catch {
                        guard generation == attempt, player.currentItem === playerItem, !Task.isCancelled else { return }
                        subtitleError = (error as? PlaybackFailure)?.localizedDescription ?? "The selected subtitle could not be loaded."
                    }
                    return
                }
                if case let .plexEpisode(fallback) = mode {
                    if let fallback, fallback != trackID { selectExternalSubtitle(fallback) }
                } else {
                    subtitleError = (error as? PlaybackFailure)?.localizedDescription ?? "The selected subtitle could not be loaded."
                }
            }
        }
    }

    private func jellyfinDirectEpisodeTextScope(for track: PlaybackSubtitleTrack, in stream: PlaybackServer.Stream)
        -> JellyfinSecondarySubtitleChoices.Scope? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone, request.serverKind == .jellyfin, permitsEpisodeTracks,
              request.localURL == nil, stream.sessionID?.isEmpty == false, let choice = JellyfinDirectEpisodeText(track),
              PlaybackEpisodeTrackSelection.matchesCanonicalJellyfinDirectOffer(stream, itemID: request.itemID),
              JellyfinEpisodeStepStartup.exactDirectText(
                choice, in: stream.externalSubtitles, provider: stream.information?.subtitles ?? []
              ) == track else { return nil }
        return authorizedSecondaryChoiceScope(for: stream)
        #else
        return nil
        #endif
    }

    func selectSecondaryExternalSubtitle(_ trackID: Int?, explicitly: Bool = false,
                                         restoringScope: JellyfinSecondarySubtitleChoices.Scope? = nil) {
        secondarySubtitleLoad?.cancel()
        secondarySubtitleLoad = nil
        subtitleError = nil
        selectedSecondaryExternalSubtitle = nil
        secondarySubtitleCues = nil
        updateSubtitleObserver()
        if explicitly && trackID == nil { rememberSecondarySubtitle(.off) }
        guard let trackID, let track = secondarySubtitleTracks.first(where: { $0.id == trackID }),
              let playerItem = player.currentItem else { return }
        #if os(iOS)
        let savedSidecar = downloadedSecondarySubtitleAccess?.sidecars(for: request)[track]
        if request.localURL != nil, request.downloadedJellyfinSecondarySubtitles != nil,
           (restoringScope != nil || track.secondaryRestoreMetadata != nil), savedSidecar == nil { return }
        #endif

        let loadScope: JellyfinSecondarySubtitleChoices.Scope?
        #if os(iOS) || os(tvOS)
        if stream?.verifiedJellyfinHLSSecondarySubRip.isEmpty == false {
            guard let scope = secondarySubtitleScope else { return }
            loadScope = scope
        } else {
            #if os(iOS)
            loadScope = request.localURL == nil ? restoringScope ?? (request.isMovie ? secondarySubtitleScope : nil) : nil
            #else
            loadScope = restoringScope
            #endif
        }
        #else
        loadScope = restoringScope
        #endif
        selectedSecondaryExternalSubtitle = trackID
        let attempt = generation
        secondarySubtitleLoad = Task {
            do {
                let localCues: PlaybackSubtitleCues?
                #if os(iOS)
                localCues = try track.localFile.flatMap { try savedSidecar?.load($0) }
                #else
                localCues = nil
                #endif
                let cues: PlaybackSubtitleCues
                if let localCues {
                    cues = localCues
                } else if let scope = loadScope {
                    let client = PlaybackSubtitleClient(baseURL: scope.serverURL, authorization: request.authorization,
                                                        itemID: scope.itemID, mediaSourceID: scope.sourceID)
                    let preservesEmphasis = stream.map { preservesJellyfinPortableEmphasis(track, in: $0) } == true
                    cues = try await client.loadExactText(trackID: trackID, preservesPortableEmphasis: preservesEmphasis)
                } else {
                    cues = try await loadExternalSubtitle(track)
                }
                guard generation == attempt, player.currentItem === playerItem, !Task.isCancelled else { return }
                if let loadScope, secondarySubtitleScope != loadScope {
                    selectedSecondaryExternalSubtitle = nil
                    return
                }
                #if os(iOS)
                if let savedSidecar, downloadedSecondarySubtitleAccess?.sidecars(for: request)[track] != savedSidecar {
                    selectedSecondaryExternalSubtitle = nil
                    return
                }
                #endif
                secondarySubtitleCues = cues
                updateSubtitleObserver()
                if explicitly, let metadata = track.secondaryRestoreMetadata {
                    rememberSecondarySubtitle(.track(id: trackID, metadata: metadata))
                }
            } catch {
                guard generation == attempt, player.currentItem === playerItem, !Task.isCancelled else { return }
                selectedSecondaryExternalSubtitle = nil
                if restoringScope == nil {
                    subtitleError = (error as? PlaybackFailure)?.localizedDescription ?? "The secondary subtitle could not be loaded."
                }
            }
        }
    }

    private func preservesJellyfinPortableEmphasis(_ track: PlaybackSubtitleTrack, in stream: PlaybackServer.Stream) -> Bool {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone, request.serverKind == .jellyfin,
              request.isMovie, !request.isEpisode, request.localURL == nil, request.activeRecording == nil,
              request.cinemaPreroll == nil, !request.authorization.isEmpty,
              stream.method == "DirectPlay", !stream.usesServerEncoder, !stream.hasEncodedJellyfinSubtitle,
              let origin = request.serverURL, PlaybackHTTP.sameOrigin(origin, stream.url),
              stream.sourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame,
              stream.externalSubtitles.filter({ $0.id == track.id }) == [track],
              stream.information?.subtitles.filter({ $0.id == track.id }).count == 1 else { return false }
        return track.isJellyfinExternalSubRip || track.isJellyfinExternalWebVTT
        #else
        return false
        #endif
    }

    private var secondarySubtitleScope: JellyfinSecondarySubtitleChoices.Scope? {
        guard player.currentItem != nil, let stream else { return nil }
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        if request.localURL != nil { return downloadedSecondarySubtitleAccess?.scope }
        if stream.method == "DirectPlay", !stream.usesServerEncoder,
           request.isEpisode || ["MP4", "MOV"].contains(stream.information?.container ?? "") {
            return authorizedSecondaryChoiceScope(for: stream)
        }
        #else
        if stream.method == "DirectPlay" {
            return JellyfinSecondarySubtitleChoices.Scope(request: request, sourceID: stream.sourceID)
        }
        #endif
        #if os(iOS) || os(tvOS)
        if stream.method == "Transcode", !stream.verifiedJellyfinHLSSecondarySubRip.isEmpty {
            return authorizedSecondaryChoiceScope(for: stream)
        }
        #endif
        return nil
    }

    #if os(iOS) || os(tvOS)
    private func authorizedSecondaryChoiceScope(for stream: PlaybackServer.Stream) -> JellyfinSecondarySubtitleChoices.Scope? {
        guard request.cinemaPreroll == nil, !startsPaused, !request.authorization.isEmpty,
              let origin = request.serverURL, PlaybackHTTP.sameOrigin(origin, stream.url),
              let sourceID = stream.sourceID,
              request.isEpisode || (request.isMovie && sourceID.caseInsensitiveCompare(request.itemID) == .orderedSame),
              request.mediaSourceID.map({
                  $0.caseInsensitiveCompare(sourceID) == .orderedSame
              }) ?? true, authorizesJellyfinSecondaryChoice() else { return nil }
        return JellyfinSecondarySubtitleChoices.Scope(request: request, sourceID: sourceID)
    }
    #endif

    #if os(iOS)
    private var downloadedSecondarySubtitleAccess: DownloadedJellyfinSecondarySubtitles? {
        guard request.localURL != nil, request.localURL == stream?.url, request.cinemaPreroll == nil,
              !startsPaused, !isFinished, !offersDownloadedSubtitleOff,
              let item = player.currentItem, (item.asset as? AVURLAsset)?.url == request.localURL,
              let access = request.downloadedJellyfinSecondarySubtitles, authorizesJellyfinSecondaryChoice(),
              access.permits(request) else { return nil }
        return access
    }

    var displaysVerifiedDownloadedSecondarySubtitle: Bool {
        guard secondarySubtitlePresentation != nil, let trackID = selectedSecondaryExternalSubtitle,
              externalSubtitleTracks.first(where: { $0.id == trackID })?.secondaryRestoreMetadata != nil else { return false }
        return downloadedSecondarySubtitleAccess != nil
    }

    var iPhoneSecondarySubtitleSettings: IPhoneJellyfinSecondarySubtitlePreferences.Settings? {
        guard let scope = secondarySubtitleScope, let defaults = secondarySubtitleDefaults else { return nil }
        return IPhoneJellyfinSecondarySubtitlePreferences(
            data: defaults.data(forKey: IPhoneJellyfinSecondarySubtitlePreferences.storageKey) ?? Data()
        ).settings(for: scope.accountID)
    }
    #endif

    private func restoreSecondarySubtitle(attempt: Int) {
        guard generation == attempt, prompt == nil, !isFinished,
              let defaults = secondarySubtitleDefaults, let scope = secondarySubtitleScope else { return }
        let choices = JellyfinSecondarySubtitleChoices(data: defaults.data(forKey: JellyfinSecondarySubtitleChoices.storageKey) ?? Data())
        #if os(iOS)
        guard iPhoneSecondarySubtitleSettings?.enabled == true else { return }
        restoreExactSecondarySubtitle(choices, for: scope)
        #else
        guard defaults.bool(forKey: SecondarySubtitleRules.enabledPreferenceKey) else { return }
        #if os(tvOS)
        if stream?.verifiedJellyfinHLSSecondarySubRip.isEmpty == false {
            restoreExactSecondarySubtitle(choices, for: scope)
            return
        }
        #endif
        if let id = choices.restoredTrack(for: scope, in: secondarySubtitleTracks) {
            selectSecondaryExternalSubtitle(id)
        }
        #endif
    }

    #if os(iOS) || os(tvOS)
    private func restoreExactSecondarySubtitle(_ choices: JellyfinSecondarySubtitleChoices,
                                               for scope: JellyfinSecondarySubtitleChoices.Scope) {
        let authorizedSidecars = exactSecondaryTextSidecars(in: secondarySubtitleTracks)
        if let id = choices.restoredTrack(for: scope, in: authorizedSidecars) {
            selectSecondaryExternalSubtitle(id, restoringScope: scope)
        }
    }

    private func exactSecondaryTextSidecars(in tracks: [PlaybackSubtitleTrack]) -> [PlaybackSubtitleTrack] {
        #if os(iOS)
        if let access = downloadedSecondarySubtitleAccess {
            let saved = access.sidecars(for: request)
            return tracks.filter { saved[$0] != nil }
        }
        #endif
        return tracks.filter { track in
            track.savedFormat == .text && track.secondaryRestoreMetadata?.isExternal == true
                && TextSubtitleFormat(codec: track.secondaryRestoreMetadata?.codec) != nil
                && stream?.information?.subtitles.filter({ $0.id == track.id }).count == 1
        }
    }
    #endif

    private func rememberSecondarySubtitle(_ choice: JellyfinSecondarySubtitleChoices.Choice) {
        guard let defaults = secondarySubtitleDefaults, let scope = secondarySubtitleScope else { return }
        let key = JellyfinSecondarySubtitleChoices.storageKey
        var choices = JellyfinSecondarySubtitleChoices(data: defaults.data(forKey: key) ?? Data())
        choices[scope] = choice
        defaults.set(choices.data, forKey: key)
    }

    var offersPrimarySubtitleDelay: Bool {
        selectedExternalSubtitle != nil && !request.isAudio && !isLoading && !isFinished && prompt == nil
    }

    #if os(iOS)
    struct IPhonePrimaryTextCaptionTarget: Equatable {
        let item: ObjectIdentifier
        let sourceID: String
        let track: PlaybackSubtitleTrack
        let generation: Int
    }

    var iPhonePrimaryTextCaptionTarget: IPhonePrimaryTextCaptionTarget? {
        guard UIDevice.current.userInterfaceIdiom == .phone, request.serverKind == .jellyfin,
              request.localURL == nil, request.cinemaPreroll == nil, !startsPaused, !request.isLive, !request.isAudio,
              !request.userID.isEmpty, !request.accessToken.isEmpty, !request.authorization.isEmpty,
              offersPrimarySubtitleDelay, !isChangingStreamingQuality, subtitleCues != nil, bitmapSubtitleCues == nil,
              selectedBurnedSubtitleID == nil, let item = player.currentItem, let stream, !stream.hasEncodedJellyfinSubtitle,
              let sourceID = stream.sourceID, !sourceID.isEmpty, let trackID = selectedExternalSubtitle,
              let server, let origin = request.serverURL, PlaybackHTTP.sameOrigin(origin, server.baseURL),
              PlaybackHTTP.sameOrigin(server.baseURL, stream.url) else { return nil }
        let matches = stream.externalSubtitles.filter { $0.id == trackID }
        guard let track = matches.first, matches.count == 1, primarySubtitleTrack(trackID) == track,
              track.savedFormat == .text, track.localFile == nil, track.serverPath?.isEmpty == false,
              track.secondaryRestoreMetadata?.isExternal == true else { return nil }
        return IPhonePrimaryTextCaptionTarget(item: ObjectIdentifier(item), sourceID: sourceID, track: track, generation: generation)
    }
    #endif

    func setPrimarySubtitleDelay(_ milliseconds: Int) {
        guard offersPrimarySubtitleDelay else { return }
        primarySubtitleDelayMilliseconds = milliseconds
        updateSubtitleText()
    }

    var primarySubtitlePreview: PrimarySubtitleCuePreview? {
        if adjustsOnlineJellyfinBitmapTiming {
            return bitmapSubtitleCues?.preview(at: currentMediaTime, delayMilliseconds: primarySubtitleDelayMilliseconds)
        }
        return subtitleCues?.preview(at: currentMediaTime, delayMilliseconds: primarySubtitleDelayMilliseconds)
    }

    private var adjustsOnlineJellyfinBitmapTiming: Bool {
        #if os(iOS)
        // Online bitmap timelines are installed only after an authenticated Jellyfin PGS read.
        UIDevice.current.userInterfaceIdiom == .phone && request.serverKind == .jellyfin
            && request.localURL == nil && selectedExternalSubtitle != nil && bitmapSubtitleCues != nil
        #elseif os(tvOS)
        hasTVPrimaryBitmapTiming
        #else
        false
        #endif
    }

    #if os(tvOS)
    var hasTVPrimaryBitmapTiming: Bool {
        guard request.serverKind == .jellyfin, request.localURL == nil, bitmapSubtitleCues != nil,
              let trackID = selectedExternalSubtitle, let stream else { return false }
        if stream.method == "DirectPlay" {
            return stream.externalSubtitles.contains { $0.id == trackID && $0.isExternalPGSSidecar }
        }
        return stream.url.pathExtension.lowercased() == "m3u8" && !stream.hasEncodedJellyfinSubtitle
            && stream.jellyfinBitmapTracks.contains { $0.id == trackID }
    }
    #endif

    var secondarySubtitleDelayMilliseconds: Int { Int((secondarySubtitleDelay * 1_000).rounded()) }

    var secondarySubtitlePreview: PrimarySubtitleCuePreview? {
        guard !request.isLive, let cues = secondarySubtitleCues, !cues.isEmpty else { return nil }
        return cues.preview(at: currentMediaTime, delayMilliseconds: secondarySubtitleDelayMilliseconds)
    }

    func setSecondarySubtitleDelay(_ value: Double) {
        secondarySubtitleDelay = SecondarySubtitleRules.delay(value)
        updateSubtitleText()
    }

    var remoteSubtitleTarget: RemoteSubtitleDownloadTarget? {
        guard request.serverKind != nil, !request.isAudio, !request.isLive, !startsPaused, request.cinemaPreroll == nil,
              request.localURL == nil, !request.accessToken.isEmpty, !isLoading, !isFinished, prompt == nil,
              !isChangingStreamingQuality, let item = player.currentItem,
              let stream, stream.method == "DirectPlay", let sourceID = stream.sourceID, !sourceID.isEmpty else { return nil }
        let plexPartID = stream.plexPart?.id
        guard request.serverKind != .plex || (plexPartID ?? 0) > 0 else { return nil }
        return RemoteSubtitleDownloadTarget(id: ObjectIdentifier(item), generation: generation, sourceID: sourceID,
                                            plexPartID: plexPartID)
    }

    func remoteSubtitleClient(for target: RemoteSubtitleDownloadTarget) -> RemoteSubtitleDownloadClient? {
        guard remoteSubtitleTarget == target, let baseURL = request.serverURL, let kind = request.serverKind,
              let deviceID = request.deviceID, !request.userID.isEmpty else { return nil }
        let account = ServerSession(baseURL: baseURL, serverName: kind.name, kind: kind, userID: request.userID,
                                    userName: "", token: request.accessToken, deviceID: deviceID)
        guard request.accountID == account.accountID else { return nil }
        #if os(tvOS)
        if kind == .jellyfin {
            return RemoteSubtitleDownloadClient(server: MediaServer(session: account), itemID: target.sourceID,
                                                sourceID: target.sourceID, jellyfinEditionParentID: request.itemID)
        }
        #endif
        return RemoteSubtitleDownloadClient(server: MediaServer(session: account), itemID: request.itemID,
                                            sourceID: target.sourceID, plexPartID: target.plexPartID)
    }

    #if os(iOS)
    func updatedSeriesAudio(for id: NativeMediaTrack.ID, viewer: ServerSession, data: Data) -> Data? {
        updatedSeriesAudio(viewer: viewer, data: data) { mediaTracks.selectedSeriesAudioIdentity(id, for: $0) }
    }
    #elseif os(tvOS)
    func updatedSeriesAudio(for option: AVMediaSelectionOption?, in group: AVMediaSelectionGroup,
                            viewer: ServerSession, data: Data) -> Data? {
        updatedSeriesAudio(viewer: viewer, data: data) { item in
            guard let identity = mediaTracks.selectedSeriesAudioIdentity(option, in: group, for: item) else { return nil }
            if permitsEpisodeTracks, let stream,
               PlaybackEpisodeTrackSelection.matchesCanonicalJellyfinDirectOffer(stream, itemID: request.itemID) {
                tvDirectJellyfinEpisodeStepAudio = identity
            }
            return identity
        }
    }
    #endif

    #if os(tvOS) || os(iOS)
    private func updatedSeriesAudio(viewer: ServerSession, data: Data,
                                    selectedIdentity: (AVPlayerItem) -> PlaybackEpisodeTrackIdentity?) -> Data? {
        guard request.isEpisode, request.matchesServerSession(viewer), let episode = request.episodeContext,
              let scope = JellyfinSeriesAudioChoices.Scope(session: viewer, seriesID: episode.seriesID),
              let target = remoteSubtitleTarget, request.mediaSourceID == nil
                || request.mediaSourceID?.caseInsensitiveCompare(target.sourceID) == .orderedSame,
              let item = player.currentItem, let tracks = stream?.information?.audio,
              let identity = selectedIdentity(item) else { return nil }
        var choices = JellyfinSeriesAudioChoices(data: data)
        return choices.remember(identity, for: scope, in: tracks) ? choices.data : nil
    }
    #endif

    #if os(tvOS)
    func primarySeriesSubtitleAction(_ option: AVMediaSelectionOption?,
                                     in group: AVMediaSelectionGroup) -> PrimarySeriesSubtitleAction? {
        guard let item = player.currentItem else { return nil }
        return mediaTracks.primarySeriesSubtitleAction(option, in: group, for: item)
    }
    #endif

    func updatedPrimarySeriesSubtitles(for action: PrimarySeriesSubtitleAction, viewer: ServerSession, data: Data) -> Data? {
        guard request.isEpisode, request.matchesServerSession(viewer), let episode = request.episodeContext,
              let scope = JellyfinSeriesPrimarySubtitleChoices.Scope(session: viewer, seriesID: episode.seriesID),
              remoteSubtitleTarget != nil, let stream else { return nil }
        #if os(tvOS)
        tvDirectJellyfinEpisodeStepEmbeddedText = nil
        #endif
        let providerTracks = stream.information?.subtitles ?? []
        let choice: PlaybackSubtitleChoice
        switch action {
        case .off:
            guard selectedExternalSubtitle == nil, selectedBurnedSubtitleID == nil else { return nil }
            #if os(tvOS)
            rememberEpisodeSubtitle(.off)
            #endif
            choice = .off
        case .external(let id):
            let sourceTracks = stream.externalSubtitles.filter { $0.id == id }
            let currentTracks = externalSubtitleTracks.filter { $0.id == id }
            guard selectedExternalSubtitle == id, sourceTracks.count == 1, sourceTracks == currentTracks else { return nil }
            #if os(iOS)
            // The iPhone in-player bitmap choice applies only to the current playback.
            guard !sourceTracks[0].isExternalPGSSidecar else { return nil }
            #endif
            choice = .track(id)
        case .embedded(let id):
            #if os(iOS)
            guard selectedEmbeddedSubtitle == id else { return nil }
            #endif
            let embedded = embeddedSubtitleTracks.compactMap { track in track.episodeIdentity.map { (track.id, $0) } }
            guard selectedExternalSubtitle == nil,
                  let identity = embedded.first(where: { $0.0 == id })?.1, identity.match(in: embedded) == id,
                  let serverIndex = JellyfinSeriesPrimarySubtitleChoices.matchingEmbeddedTrack(identity, in: providerTracks) else { return nil }
            #if os(tvOS)
            rememberEpisodeSubtitle(.track(identity))
            #endif
            choice = .track(serverIndex)
        }
        var choices = JellyfinSeriesPrimarySubtitleChoices(data: data)
        return choices.remember(choice, for: scope, in: providerTracks) ? choices.data : nil
    }

    #if os(tvOS)
    func remoteSubtitleSearchLanguage(for target: RemoteSubtitleDownloadTarget, preferred: String?) -> String? {
        guard remoteSubtitleTarget == target, let stream else { return nil }
        return RemoteSubtitleSearchLanguages.initialLanguage(
            preferred: preferred, subtitleLanguages: stream.information?.subtitles.compactMap(\.language) ?? [],
            audioLanguages: stream.information?.audio.compactMap(\.language) ?? []
        )
    }
    #endif

    func selectDownloadedSubtitle(_ download: DownloadedSubtitleSelection, for target: RemoteSubtitleDownloadTarget) -> Bool {
        guard remoteSubtitleTarget == target, !Task.isCancelled else { return false }
        let previousSecondary = externalSubtitleTracks.first { $0.id == selectedSecondaryExternalSubtitle }
        externalSubtitleTracks = download.tracks
        selectExternalSubtitle(download.track.id, explicitly: true)
        if let previousSecondary {
            let matching = secondarySubtitleTracks.filter { $0.matchesSourceMetadata(of: previousSecondary) }
            let refreshedID = matching.count == 1 ? matching.first?.id : nil
            if refreshedID != selectedSecondaryExternalSubtitle { selectSecondaryExternalSubtitle(refreshedID) }
        }
        return true
    }

    #if MOONFIN_AETHER_COMPATIBILITY
    private func selectSavedCompatibilitySubtitle(_ track: PlaybackSubtitleTrack, for playback: AetherCompatibilityPlayback) {
        guard let local = request.localURL, request.downloadedMatroskaPlayback?.permits(request, url: local) == true,
              let file = track.localFile, file.isFileURL,
              file.deletingLastPathComponent() == local.deletingLastPathComponent(),
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
              (1...track.savedFormat.maximumBytes).contains(size) else { return }
        selectedExternalSubtitle = track.id
        let attempt = generation
        subtitleLoad = Task {
            do {
                let content = try await loadSavedExternalSubtitle(track, from: file)
                guard generation == attempt, compatibilityPlayback === playback, !Task.isCancelled,
                      request.downloadedMatroskaPlayback?.permits(request, url: local) == true else { return }
                applyExternalSubtitle(content)
            } catch {
                guard generation == attempt, compatibilityPlayback === playback, !Task.isCancelled else { return }
                selectedExternalSubtitle = nil
                subtitleError = "The selected subtitle could not be loaded."
            }
        }
    }
    #endif

    private func loadSavedExternalSubtitle(_ track: PlaybackSubtitleTrack, from file: URL) async throws -> PrimaryExternalSubtitle {
        if track.savedFormat == .pgs { return .bitmap(try await PGSSubtitleTimeline.load(from: file)) }
        return .text(try PlaybackSubtitleCues.readable(Data(contentsOf: file, options: .mappedIfSafe)))
    }

    private func applyExternalSubtitle(_ content: PrimaryExternalSubtitle) {
        switch content {
        case .text(let cues): setExternalSubtitle(cues)
        case .bitmap(let cues): setExternalSubtitle(nil, bitmap: cues)
        }
    }

    private func resetExternalSubtitles() {
        holdsJellyfinHLSReplacementSubtitle = false
        selectExternalSubtitle(nil)
        selectSecondaryExternalSubtitle(nil)
        primarySubtitleDelayMilliseconds = 0
        secondarySubtitleDelay = 0
        externalSubtitleTracks = []
    }

    private func primarySubtitleTrack(_ id: Int) -> PlaybackSubtitleTrack? {
        if let track = streamedJellyfinEmbeddedPGSTracks.first(where: { $0.id == id }) { return track }
        return externalSubtitleTracks.first { $0.id == id }
    }

    private func jellyfinPrimaryPGSClient(for track: PlaybackSubtitleTrack) -> PlaybackSubtitleClient? {
        guard let stream else { return nil }
        if track.isExternalPGSSidecar, stream.method == "DirectPlay", stream.externalSubtitles.contains(track) {
            return jellyfinPGSClient(for: stream)
        }
        if streamedJellyfinEmbeddedPGSTracks.contains(track) { return jellyfinPGSClient(for: stream) }
        return nil
    }

    private func jellyfinPGSClient(for stream: PlaybackServer.Stream) -> PlaybackSubtitleClient? {
        guard request.serverKind == .jellyfin, request.localURL == nil, !request.isAudio, !request.isLive,
              !request.userID.isEmpty, !request.accessToken.isEmpty, !request.authorization.isEmpty,
              let baseURL = server?.baseURL, let sourceID = stream.sourceID, !sourceID.isEmpty else { return nil }
        return PlaybackSubtitleClient(baseURL: baseURL, authorization: request.authorization,
                                      itemID: request.itemID, mediaSourceID: sourceID)
    }

    private func jellyfinHLSPrimarySubRipScope(for track: PlaybackSubtitleTrack) -> JellyfinSecondarySubtitleChoices.Scope? {
        #if os(iOS) || os(tvOS)
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard request.isEpisode, request.episodeContext != nil,
              request.trackSelection?.subtitles == .off, let stream,
              stream.sourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame,
              server?.jellyfinCleanHLSAudioTrack(in: stream) != nil, stream.matchesJellyfinHLSPrimarySubRip(track) else { return nil }
        return authorizedSecondaryChoiceScope(for: stream)
        #else
        return nil
        #endif
    }

    private func loadExternalSubtitle(_ track: PlaybackSubtitleTrack, verifiedPlexSidecar: Bool = false) async throws -> PlaybackSubtitleCues {
        if let localFile = track.localFile, request.localURL != nil {
            return try PlaybackSubtitleCues.readable(Data(contentsOf: localFile, options: .mappedIfSafe))
        }
        if let source = track.plexSource, request.serverKind == .plex, let deviceID = request.deviceID,
           let server, let stream {
            let isChosenSplitSidecar = request.trackSelection?.plexSidecarSubtitle != nil && stream.preferredExternalSubtitle == track.id
            let transport: PlexStreamClient.Transport = isChosenSplitSidecar || verifiedPlexSidecar
                ? { try await PlexSubtitleClient.loadVerifiedSidecarBytes($0) } : server.plexTransport
            let client = PlexSubtitleClient(baseURL: server.baseURL, deviceID: deviceID, token: request.accessToken,
                                            transport: transport)
            return try await client.load(source, partOffset: stream.partOffset)
        }
        guard let baseURL = server?.baseURL, let sourceID = stream?.sourceID else {
            throw PlaybackFailure("The selected subtitle is unavailable.")
        }
        let client = PlaybackSubtitleClient(
            baseURL: baseURL, authorization: request.authorization, itemID: request.itemID, mediaSourceID: sourceID
        )
        return try await client.load(trackID: track.id)
    }

    private func rememberEpisodeSubtitle(_ selection: PlaybackEpisodeTrackSelection.Subtitle?) {
        if permitsEpisodeTracks {
            pendingEpisodeTracks?.subtitle = nil
            recordedEpisodeTracks.subtitle = selection
        } else if permitsPlexEpisodeTracks(for: stream) {
            recordedEpisodeTracks.subtitle = selection == .off ? .off : nil
        } else if keepsDirectSplitPrimarySubtitlesOff, selection != .off {
            keepsDirectSplitPrimarySubtitlesOff = false
            restoreAutomaticPlexMediaSelection()
        } else if permitsCappedPlexSubtitleSelection(for: stream) {
            if selection == .off {
                recordedCappedPlexSubtitle = .off
                useExplicitPlexMediaSelection()
            } else if recordedCappedPlexSubtitle != nil {
                recordedCappedPlexSubtitle = nil
                restoreAutomaticPlexMediaSelection()
            }
        }
    }

    private func applyEpisodeTracks(to item: AVPlayerItem) {
        guard player.currentItem === item, let selection = pendingEpisodeTracks else { return }
        pendingEpisodeTracks = nil
        if let audio = selection.audio,
           let match = audio.match(in: audioTracks.compactMap({ track in track.episodeIdentity.map { (track.id, $0) } })) {
            mediaTracks.selectAudioTrack(match)
        }
        switch selection.subtitle {
        case .off:
            if mediaTracks.canSelectEmbeddedSubtitle(nil) {
                selectExternalSubtitle(nil)
                mediaTracks.selectEmbeddedSubtitle(nil)
            }
        case .track(let identity):
            enum SubtitleSource {
                case embedded(NativeMediaTrack.ID), external(Int)
            }
            typealias Candidate = (id: SubtitleSource, track: PlaybackEpisodeTrackIdentity)
            let embedded: [Candidate] = embeddedSubtitleTracks.compactMap { track in
                track.episodeIdentity.map { (.embedded(track.id), $0) }
            }
            let external: [Candidate] = externalSubtitleTracks.compactMap { track in
                track.episodeIdentity.map { (.external(track.id), $0) }
            }
            switch identity.match(in: embedded + external) {
            case .embedded(let id):
                selectExternalSubtitle(nil)
                mediaTracks.selectEmbeddedSubtitle(id)
            case .external(let id):
                if selectedExternalSubtitle != id { selectExternalSubtitle(id) }
            case nil: break
            }
        case .plexEmbedded, .jellyfinExternalPGS, .jellyfinEmbeddedPGS, nil: break
        }
    }

    func setExternalSubtitle(_ cues: PlaybackSubtitleCues?, bitmap: PGSSubtitleTimeline? = nil) {
        verifiedJellyfinHLSPrimarySubRip = nil
        verifiedJellyfinDirectEpisodeText = nil
        subtitleCues = cues
        bitmapSubtitleCues = bitmap
        bitmapRenderer.reset { self.subtitleBitmap = $0 }
        updateSubtitleObserver()
    }

    private func updateSubtitleObserver() {
        updateSubtitleText()
        if subtitleCues == nil, secondarySubtitleCues == nil, bitmapSubtitleCues == nil {
            if let subtitleObserver {
                player.removeTimeObserver(subtitleObserver)
                self.subtitleObserver = nil
            }
        } else if subtitleObserver == nil, player.currentItem != nil {
            subtitleObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.updateSubtitleText() }
            }
        }
    }

    private func updateSubtitleText() {
        if holdsJellyfinHLSReplacementSubtitle, seeking { return }
        var primary: PlaybackSubtitlePresentation?
        var secondary: PlaybackSubtitlePresentation?
        var frameIndex: Int?
        if !seeking, !isFinished, prompt == nil, subtitleCues != nil || secondarySubtitleCues != nil || bitmapSubtitleCues != nil {
            let playerTime = currentTime
            let position = timeline.resolve(playerTime: playerTime)
            if !position.isFinished, position.playerTime <= playerTime {
                let adjustedTextTime = position.mediaTime - Double(primarySubtitleDelayMilliseconds) / 1_000
                primary = subtitleCues?.presentation(at: adjustedTextTime)
                let adjustsBitmapTiming = request.localURL != nil || adjustsOnlineJellyfinBitmapTiming
                let bitmapTime = adjustsBitmapTiming ? adjustedTextTime : position.mediaTime
                frameIndex = bitmapSubtitleCues?.frameIndex(at: bitmapTime)
                secondary = secondarySubtitleCues?.presentation(
                    at: SecondarySubtitleRules.cueTime(mediaTime: position.mediaTime, delay: secondarySubtitleDelay)
                )
            }
        }
        if primary != primarySubtitlePresentation { primarySubtitlePresentation = primary }
        if secondary != secondarySubtitlePresentation { secondarySubtitlePresentation = secondary }
        bitmapRenderer.update(timeline: bitmapSubtitleCues, index: frameIndex) { [weak self] in self?.subtitleBitmap = $0 }
    }

    #if os(iOS)
    func jellyfinTimelineStoryboard(isCurrentProfile: @escaping () -> Bool) -> VideoTimelineStoryboardSource? {
        guard request.serverKind == .jellyfin, request.localURL == nil, !request.isAudio, !request.isLive,
              request.cinemaPreroll == nil, !isLoading, !isFinished, prompt == nil,
              let scope = jellyfinTimelineScope, let duration = navigationDuration,
              let sourceID = stream?.sourceID, !sourceID.isEmpty,
              let client = navigationClient, client.sourceID == sourceID, isCurrentProfile() else { return nil }
        return VideoTimelineStoryboardSource(
            scope: scope, sourceDuration: duration,
            thumbnail: { [weak self] position in
                await self?.jellyfinTimelinePreview(at: position, scope: scope, client: client,
                                                    isCurrentProfile: isCurrentProfile)
            }, filmstrip: { [weak self] positions in
                let limit = VideoTimelineStoryboardGeometry.maxStripNeighborsPerSide * 2
                guard let self, positions.count <= limit else { return [:] }
                var frames: [Double: CGImage] = [:]
                for position in Set(positions.filter(\.isFinite)).sorted() {
                    if let image = await jellyfinTimelinePreview(at: position, scope: scope, client: client,
                                                                  isCurrentProfile: isCurrentProfile) {
                        frames[position] = image
                    }
                }
                guard !Task.isCancelled, jellyfinTimelineScope == scope, isCurrentProfile() else { return [:] }
                return frames
            },
            scrubActions: VideoTimelineScrubActions(begin: { [weak self] in
                guard isCurrentProfile() else { return nil }
                return self?.beginJellyfinTimelineScrub(scope: scope)
            }, previewReady: { [weak self] id in
                guard isCurrentProfile() else { return }
                self?.holdJellyfinTimelineScrub(id)
            }, seek: { [weak self] id, position in
                guard let self else { return }
                if !Task.isCancelled, isCurrentProfile(), currentJellyfinTimelineScrub(id) != nil {
                    await seekFromNavigation(to: position)
                }
                finishJellyfinTimelineScrub(id, isCurrentProfile: isCurrentProfile())
            }, cancel: { [weak self] id in
                self?.finishJellyfinTimelineScrub(id, isCurrentProfile: isCurrentProfile())
            })
        )
    }

    private func jellyfinTimelinePreview(at position: Double, scope: UUID, client: PlaybackNavigationClient,
                                         isCurrentProfile: () -> Bool) async -> CGImage? {
        guard !Task.isCancelled, jellyfinTimelineScope == scope, isCurrentProfile(),
              let duration = navigationDuration, (0...duration).contains(position),
              let preview = navigation.preview(at: position) else { return nil }
        let sheet: CGImage
        if let index = jellyfinTimelineSheets.firstIndex(where: { $0.key == preview.image }) {
            let cached = jellyfinTimelineSheets.remove(at: index)
            jellyfinTimelineSheets.append(cached)
            sheet = cached.image
        } else {
            guard let request = client.previewRequest(preview.image),
                  let loaded = await PlaybackNavigationImages.remote(request),
                  !Task.isCancelled, jellyfinTimelineScope == scope, isCurrentProfile() else { return nil }
            // Keep the center sheet and the nearest distinct sheets without growing across a long drag.
            jellyfinTimelineSheets.append((preview.image, loaded))
            if jellyfinTimelineSheets.count > 3 { jellyfinTimelineSheets.removeFirst() }
            sheet = loaded
        }
        return PlaybackNavigationImages.crop(sheet, to: preview.sourceRect)
    }

    private func beginJellyfinTimelineScrub(scope: UUID) -> UUID? {
        guard jellyfinTimelineScope == scope, jellyfinTimelineScrub == nil, !hasTemporaryNavigationPause,
              !isLoading, !seeking, !isFinished, prompt == nil, let item = player.currentItem,
              player.timeControlStatus != .paused else { return nil }
        let scrub = JellyfinTimelineScrub(scope: scope, item: item)
        jellyfinTimelineScrub = scrub
        return scrub.id
    }

    private func currentJellyfinTimelineScrub(_ id: UUID) -> JellyfinTimelineScrub? {
        guard let scrub = jellyfinTimelineScrub, scrub.id == id, scrub.scope == jellyfinTimelineScope,
              scrub.item === player.currentItem, !isLoading, !isFinished, prompt == nil else { return nil }
        return scrub
    }

    private func holdJellyfinTimelineScrub(_ id: UUID) {
        guard let scrub = currentJellyfinTimelineScrub(id), scrub.resumeRate == nil,
              !seeking, !hasTemporaryNavigationPause, player.timeControlStatus != .paused else { return }
        jellyfinTimelineScrub?.resumeRate = player.rate > 0 ? player.rate : player.defaultRate
        unpauseRewindPosition = nil
        player.pause()
    }

    private func finishJellyfinTimelineScrub(_ id: UUID, isCurrentProfile: Bool) {
        guard jellyfinTimelineScrub?.id == id else { return }
        defer { jellyfinTimelineScrub = nil }
        guard !Task.isCancelled, isCurrentProfile, let rate = currentJellyfinTimelineScrub(id)?.resumeRate,
              !seeking, navigationResumeRate == nil, player.timeControlStatus == .paused else { return }
        unpauseRewindPosition = nil
        player.playImmediately(atRate: rate)
    }

    func plexTimelineStoryboard(isCurrentProfile: @escaping () -> Bool) -> VideoTimelineStoryboardSource? {
        guard request.serverKind == .plex, request.localURL == nil, !request.isAudio, !request.isLive,
              let stream, let sessionID = stream.sessionID, let scope = UUID(uuidString: sessionID),
              let sourceID = stream.sourceID, let media = stream.plexMedia, media.sourceID == sourceID,
              media.indexedPreviewItemID == request.itemID, let duration = media.runtime, duration > 0,
              isCurrentProfile() else { return nil }
        return VideoTimelineStoryboardSource(scope: scope, sourceDuration: duration, thumbnail: { [weak self] position in
            await self?.plexIndexedPreview(at: position, sessionID: sessionID, sourceID: sourceID,
                                           isCurrentProfile: isCurrentProfile)
        }, filmstrip: { [weak self] positions in
            await self?.plexIndexedFilmstrip(at: positions, sessionID: sessionID, sourceID: sourceID,
                                             isCurrentProfile: isCurrentProfile) ?? [:]
        }, scrubActions: VideoTimelineScrubActions(begin: { [weak self] in
            guard isCurrentProfile() else { return nil }
            return self?.beginPlexTimelineScrub(sessionID: sessionID, sourceID: sourceID)
        }, previewReady: { _ in }, seek: { [weak self] id, position in
            guard let self else { return }
            if isCurrentProfile(), let scrub = plexTimelineScrub, scrub.id == id, isCurrentPlexTimelineScrub(scrub) {
                await seekFromNavigation(to: position)
            }
            finishPlexTimelineScrub(id, isCurrentProfile: isCurrentProfile())
        }, cancel: { [weak self] id in
            self?.finishPlexTimelineScrub(id, isCurrentProfile: isCurrentProfile())
        }))
    }

    private func beginPlexTimelineScrub(sessionID: String, sourceID: String) -> UUID? {
        guard !hasTemporaryNavigationPause, !isLoading, !seeking, !isFinished, prompt == nil,
              player.currentItem != nil, player.timeControlStatus != .paused,
              let stream, stream.sessionID == sessionID, stream.sourceID == sourceID,
              stream.plexMedia?.indexedPreviewPath(itemID: request.itemID, sourcePosition: navigationPosition) != nil else {
            return nil
        }
        let rate = player.rate > 0 ? player.rate : player.defaultRate
        let scrub = PlexTimelineScrub(generation: generation, sessionID: sessionID, sourceID: sourceID, rate: rate)
        plexTimelineScrub = scrub
        unpauseRewindPosition = nil
        player.pause()
        return scrub.id
    }

    private func isCurrentPlexTimelineScrub(_ scrub: PlexTimelineScrub) -> Bool {
        scrub.generation == generation && stream?.sessionID == scrub.sessionID && stream?.sourceID == scrub.sourceID
    }

    private func finishPlexTimelineScrub(_ id: UUID, isCurrentProfile: Bool) {
        guard let scrub = plexTimelineScrub, scrub.id == id else { return }
        defer { plexTimelineScrub = nil }
        guard !Task.isCancelled, isCurrentProfile, isCurrentPlexTimelineScrub(scrub),
              !isLoading, !seeking, !isFinished, prompt == nil, navigationResumeRate == nil,
              player.currentItem != nil, player.timeControlStatus == .paused else { return }
        unpauseRewindPosition = nil
        player.playImmediately(atRate: scrub.rate)
    }

    private func plexIndexedFilmstrip(at positions: [Double], sessionID: String, sourceID: String,
                                      isCurrentProfile: @escaping () -> Bool) async -> [Double: CGImage] {
        let maxNeighbors = VideoTimelineStoryboardGeometry.maxStripNeighborsPerSide * 2
        guard positions.count <= maxNeighbors, !Task.isCancelled, isCurrentProfile() else { return [:] }
        let attempt = generation
        let images = await withTaskGroup(of: (Double, CGImage?).self, returning: [Double: CGImage].self) { group in
            for position in Set(positions.filter(\.isFinite)) {
                group.addTask {
                    let image = await self.plexIndexedPreview(at: position, sessionID: sessionID, sourceID: sourceID,
                                                              isCurrentProfile: isCurrentProfile)
                    return (position, image)
                }
            }
            var loaded: [Double: CGImage] = [:]
            for await (position, image) in group { loaded[position] = image }
            return loaded
        }
        guard !Task.isCancelled, generation == attempt, isCurrentProfile(),
              stream?.sessionID == sessionID, stream?.sourceID == sourceID else { return [:] }
        return images
    }

    private func plexIndexedPreview(at position: Double, sessionID: String, sourceID: String,
                                    isCurrentProfile: () -> Bool) async -> CGImage? {
        guard !Task.isCancelled, isCurrentProfile(), let server, server.baseURL == request.serverURL,
              ["http", "https"].contains(server.baseURL.scheme?.lowercased() ?? ""),
              server.baseURL.user == nil, server.baseURL.password == nil,
              let deviceID = request.deviceID, !deviceID.isEmpty, !request.accessToken.isEmpty,
              let stream, stream.sessionID == sessionID, stream.sourceID == sourceID,
              let path = stream.plexMedia?.indexedPreviewPath(itemID: request.itemID, sourcePosition: position),
              let address = try? PlexCatalog.url(base: server.baseURL, path: path),
              PlaybackHTTP.sameOrigin(server.baseURL, address) else { return nil }
        let attempt = generation
        var imageRequest = URLRequest(url: address, timeoutInterval: 15)
        PlexLinkClient.configure(&imageRequest, deviceID: deviceID, token: request.accessToken)
        imageRequest.setValue("image/jpeg", forHTTPHeaderField: "Accept")
        let image = await PlaybackNavigationImages.indexedJPEG(imageRequest)
        guard !Task.isCancelled, generation == attempt, isCurrentProfile(), self.server?.baseURL == server.baseURL,
              self.stream?.sessionID == sessionID, self.stream?.sourceID == sourceID,
              self.stream?.plexMedia?.indexedPreviewPath(itemID: request.itemID, sourcePosition: position) == path else { return nil }
        return image
    }
    #endif

    func navigationPreview(for image: PlaybackPreviewImage) async -> CGImage? {
        guard let request = navigationClient?.previewRequest(image) else { return nil }
        return await PlaybackNavigationImages.remote(request)
    }

    func localNavigationPreview(at position: Double) async -> CGImage? {
        guard offersLocalPreviews, let asset = player.currentItem?.asset else { return nil }
        let generator: AVAssetImageGenerator
        if let navigationImageGenerator {
            generator = navigationImageGenerator
        } else {
            generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 320, height: 200)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
            navigationImageGenerator = generator
        }
        return await PlaybackNavigationImages.local(generator, position: position)
    }

    func replay() async {
        fallbackPosition = 0
        await start(transcode: forceTranscoding)
    }

    var canSwitchLiveChannel: Bool {
        request.isLive && !isLoading && !isFinished && prompt == nil && stream != nil && liveRecoveryWork == nil
    }

    func finishForLiveChannelChange() async throws {
        guard canSwitchLiveChannel else { throw PlaybackFailure("Wait for the current channel to finish connecting.") }
        stop()
        try await awaitLiveTunerRelease(at: generation)
    }

    private func awaitLiveTunerRelease(at attempt: Int) async throws {
        let released = await reportTask?.value
        guard generation == attempt, !Task.isCancelled else { throw CancellationError() }
        guard released == true else { throw PlaybackFailure("The server didn’t confirm that the old channel closed.") }
    }

    func stop(confirmsPlexEncoderRelease: Bool = false) {
        generation += 1
        preparedMovieTracksAwaitingEdlChoice = nil
        nextUpWindow = .outside
        finishedPlexNextUpFile = nil
        finishedPlexNextUpSplitChild = nil
        finishedPlexNextUpTracks = nil
        finishedJellyfinPrimarySubtitle = nil
        finishedJellyfinEmbeddedTracks = nil
        finishedJellyfinHLSAudio = nil
        finishedJellyfinHLSExternalSubRip = nil
        finishedJellyfinDirectEpisodeText = nil
        finishedExactJellyfinMusicDirectPlay = false
        finishedExactJellyfinEpisodeForOriginal = false
        finishedExactTVAlbumEncoder = false
        #if os(iOS) || os(tvOS)
        chosenJellyfinHLSAudio = nil
        #endif
        keepsDirectSplitPrimarySubtitlesOff = false
        recordedCappedPlexAudio = nil
        recordedCappedPlexSubtitle = nil
        cancelLiveRecoveryWatch()
        liveRecoveryWork?.cancel()
        liveRecoveryWork = nil
        liveRecoveryOriginal = nil
        liveRecovery = LiveTVRecoveryState()
        liveRecoveryAttempt = nil
        #if os(iOS)
        jellyfinHLSReconnect?.cancel()
        jellyfinHLSReconnect = nil
        jellyfinHLSReconnectDeadline = nil
        jellyfinHLSStablePlaybackSince = nil
        jellyfinHLSWantsPlayback = false
        isReconnectingJellyfinHLS = false
        #endif
        #if MOONFIN_AETHER_COMPATIBILITY
        compatibilityClock?.cancel()
        compatibilityClock = nil
        compatibilityError = nil
        playedNativeFrame = false
        #endif
        partTransitionTask?.cancel()
        partTransitionTask = nil
        hasMultipleParts = false
        burnedSubtitleTracks = []
        selectedBurnedSubtitleID = nil
        isSwitchingBurnedSubtitle = false
        isSwitchingCappedPlexAudio = false
        audioTrackError = nil
        isChangingStreamingQuality = false
        streamingQualityError = nil
        markerTask?.cancel()
        markerTask = nil
        automaticMarkerSeek?.cancel()
        automaticMarkerSeek = nil
        #if os(iOS)
        automaticCreditsLandedItem = nil
        #endif
        markerState = PlaybackMarkerState()
        navigationTask?.cancel()
        navigationTask = nil
        playbackInformationTask?.cancel()
        playbackInformationTask = nil
        playbackInformation = nil
        navigationClient = nil
        navigationImageGenerator?.cancelAllCGImageGeneration()
        navigationImageGenerator = nil
        navigationResumeRate = nil
        #if os(iOS)
        plexTimelineScrub = nil
        jellyfinTimelineScrub = nil
        jellyfinTimelineScope = nil
        jellyfinTimelineSheets.removeAll()
        #endif
        navigation = PlaybackNavigationMetadata()
        #if os(tvOS)
        tvAlternateEditionChapters = []
        #endif
        navigationLoaded = false
        currentAudioChapter = nil
        confirmedMusicLibrary = false
        audiobookPlaybackState = AudiobookPlaybackState()
        cancelAudiobookSleep()
        expiredAudiobookSleep = nil
        audiobookSleepFinishedAt = nil
        resetExternalSubtitles()
        seeking = false
        lastObservedPlaybackTime = nil
        player.pause()
        if canReportPosition { reportPosition(currentMediaTime) }
        canReportPosition = false
        lastPositionReport = nil
        if startedReporting {
            reportProgress(.stop, confirmsPlexEncoderRelease: confirmsPlexEncoderRelease)
        } else if let server, let stream {
            release(stream: stream, from: server)
        }
        startedReporting = false
        #if MOONFIN_AETHER_COMPATIBILITY
        compatibilityPlayback?.engine.stop()
        compatibilityPlayback = nil
        compatibilityAttempted = false
        #endif

        removeItemObservers()
        setEditMute(false)
        replaceNativeItem(with: nil)
        stream = nil
        server = nil
        marker = nil
        segments.removeAll()
        lastProgressReport = nil
        lastReportedPause = nil
    }

    enum JellyfinQueueRetirement {
        case stopped, stopRejected, encoderReleaseRejected
    }

    func confirmJellyfinStopForQueueSelection() async -> Bool {
        await retireJellyfinQueuePlayback() == .stopped
    }

    #if os(tvOS)
    func confirmJellyfinStopForAlbumRadioSelection() async -> Bool {
        guard isExactJellyfinMusicDirectPlay else { return false }
        return await retireJellyfinQueuePlayback(refusesStopRedirects: true) == .stopped
    }
    #endif

    #if os(iOS)
    func confirmJellyfinStopForSyncPlayRejoin(item: AVPlayerItem, playSessionID: String) async -> Bool {
        guard isExactJellyfinSyncPlayOriginal, player.currentItem === item, resolvedPlaySessionID == playSessionID else {
            return false
        }
        return await retireJellyfinQueuePlayback(refusesStopRedirects: true) == .stopped
    }
    #endif

    #if os(tvOS)
    func retireTVAlbumEncoder() async -> JellyfinQueueRetirement {
        guard usesExactTVAlbumEncoder, !isRetiringTVAlbumEncoder else { return .stopRejected }
        isRetiringTVAlbumEncoder = true
        defer { isRetiringTVAlbumEncoder = false }
        return await retireJellyfinQueuePlayback(requiresAcceptedEncoderRelease: true, isTVAlbumEncoder: true)
    }
    #endif

    var permitsDownloadedOriginalAtEpisodeSwitch: Bool {
        #if os(iOS)
        canConfirmJellyfinStopForQueueSelection && !player.isExternalPlaybackActive && isExactJellyfinDownloadedEpisodePredecessor
        #else
        false
        #endif
    }

    var canConfirmJellyfinStopForQueueSelection: Bool {
        request.serverKind == .jellyfin && startedReporting && !isLoading && !seeking && !isFinished && prompt == nil
            && server != nil && stream != nil && player.currentItem != nil
    }

    private func retireJellyfinQueuePlayback(requiresAcceptedEncoderRelease: Bool = false,
                                             isTVAlbumEncoder: Bool = false,
                                             refusesStopRedirects: Bool = false) async -> JellyfinQueueRetirement {
        if let finishedReport { return await finishedReport.stop.value ? .stopped : .stopRejected }
        guard canConfirmJellyfinStopForQueueSelection, let server, let stream, let item = player.currentItem else {
            return .stopRejected
        }
        let attempt = generation
        let position = currentMediaTime
        let wasPlaying = !isPaused
        let rate = player.rate > 0 ? player.rate : player.defaultRate
        seeking = true
        player.pause()
        reportProgress(.stop, at: position, requiresAcceptedJellyfinStop: true,
                       refusesJellyfinStopRedirects: refusesStopRedirects, releaseAfterStop: !requiresAcceptedEncoderRelease)
        startedReporting = false
        if requiresAcceptedEncoderRelease {
            // This handoff owns the encoder until Stop resolves, including a concurrent Close.
            self.stream = nil
        }
        let accepted = await reportTask?.value == true
        guard generation == attempt, player.currentItem === item, !isFinished else {
            if requiresAcceptedEncoderRelease {
                // Dismissing the picker can cancel the transition task before cleanup begins.
                let cleanup = Task { await server.release(stream) }
                _ = await cleanup.value
            }
            return .stopRejected
        }
        guard accepted else {
            if requiresAcceptedEncoderRelease { self.stream = stream }
            seeking = false
            startedReporting = true
            if wasPlaying { player.playImmediately(atRate: rate) }
            return .stopRejected
        }
        if canReportPosition { reportPosition(position) }
        canReportPosition = false
        self.stream = nil

        if requiresAcceptedEncoderRelease {
            let cleanup = Task { await server.release(stream, requiresAcceptedEncoderRelease: true) }
            reportTask = cleanup
            let released = await cleanup.value
            guard generation == attempt, player.currentItem === item, !isFinished else { return .stopRejected }
            if !released {
                stop()
                let message = isTVAlbumEncoder
                    ? String(localized: "Jellyfin couldn’t confirm that the previous track’s encoder closed.")
                    : String(localized: "Jellyfin couldn’t confirm that the previous episode’s encoder closed.")
                prompt = .playback(message, canTranscode: false)
                return .encoderReleaseRejected
            }
        }
        stop()
        return .stopped
    }

    func stopWithReport() -> Task<Bool, Never>? {
        stop()
        return reportTask
    }

    func stopAndWaitForReporting() async {
        _ = await stopWithReport()?.value
    }

    func stopForEpisodeSwitch(requiring requirement: PlaybackEpisodeStop.Requirement) async -> PlaybackEpisodeStop.Result {
        switch requirement {
        case .plexOriginal(let original):
            return await stopForDirectEpisodeSwitch(original)
        case .confirmedJellyfin:
            let embedded = activeJellyfinEmbeddedPGSTracks()
            #if os(iOS) || os(tvOS)
            let embeddedHLSAudio = activeJellyfinHLSAudioForEmbeddedPGSHandoff(embedded)
            #else
            let embeddedHLSAudio: PlaybackEpisodeTrackIdentity? = nil
            #endif
            let tracks = if let embedded {
                PlaybackEpisodeTrackSelection(audio: embeddedHLSAudio ?? embedded.audio, subtitle: embedded.subtitle)
            } else {
                PlaybackEpisodeTrackSelection(
                    audio: episodeTrackSelection.audio,
                    subtitle: finishedReport?.jellyfinPrimarySubtitle
                        ?? activeJellyfinPrimarySubtitleForHandoff(includingIPhoneExternalPGS: true)
                )
            }
            #if os(iOS) || os(tvOS)
            let hlsAudio = activeJellyfinHLSAudioForHandoff()
            let externalSubRip = activeJellyfinHLSExternalSubRipForHandoff()
            #endif
            #if os(iOS)
            let directEpisodeIntent = jellyfinEpisodeStepIntent()
            let requiresEncoderRelease = embedded != nil || hlsAudio != nil || externalSubRip != nil
            #elseif os(tvOS)
            let requiresEncoderRelease = hlsAudio != nil || embeddedHLSAudio != nil || externalSubRip != nil
            #else
            let requiresEncoderRelease = false
            #endif
            switch await retireJellyfinQueuePlayback(requiresAcceptedEncoderRelease: requiresEncoderRelease) {
            case .stopped:
                #if os(iOS)
                if case .direct(let selection, .some(let subtitle)) = directEpisodeIntent {
                    return .jellyfinDirectEpisodeText(selection, subtitle: subtitle, fallback: tracks)
                }
                #endif
                #if os(iOS) || os(tvOS)
                if let externalSubRip {
                    return .jellyfinHLSAudio(externalSubRip.audio, externalSubRip: externalSubRip.subtitle, fallback: tracks)
                }
                if let hlsAudio { return .jellyfinHLSAudio(hlsAudio, fallback: tracks) }
                #endif
                return .ordinary(tracks)
            case .stopRejected: return .unconfirmedJellyfinStop
            case .encoderReleaseRejected: return .unconfirmedJellyfinEncoderRelease
            }
        case .ordinary:
            break
        }

        let finished = finishedReport
        if let bitrate = request.maxStreamingBitrate, bitrate > 0, let split = request.plexSplitEpisode,
           request.serverKind == .plex, request.trackSelection?.isExplicit != true, permitsEpisodeTrackScope, !isFinished {
            let verified = startedReporting && !isLoading && !seeking && prompt == nil
                && stream?.verifiedCappedSplitEpisode == split
            stop(confirmsPlexEncoderRelease: verified)
            let accepted = await reportTask?.value
            guard verified, accepted == true else { return .unconfirmedPlexStop }
            return .cappedSplit(bitrate: bitrate)
        }
        guard let bitrate = request.maxStreamingBitrate, verifiedPlexNextUpFile != nil else {
            let tracks = finishedPlexNextUpTracks ?? episodeTrackSelection
            await stopAndWaitForReporting()
            return .ordinary(tracks)
        }
        let audio = isFinished ? finishedPlexNextUpTracks?.audio : recordedCappedPlexAudio ?? request.requiredPlexNextUpAudio
        let subtitle = isFinished ? finishedPlexNextUpTracks?.subtitle : cappedPlexEpisodeSubtitle
        stop(confirmsPlexEncoderRelease: true)
        guard let report = finished?.stop ?? reportTask, await report.value else { return .unconfirmedPlexStop }
        return .capped(bitrate: bitrate, tracks: PlaybackEpisodeTrackSelection(audio: audio, subtitle: subtitle))
    }

    private func stopForDirectEpisodeSwitch(_ original: PlexEpisodeOriginal) async -> PlaybackEpisodeStop.Result {
        guard permitsEpisodeTrackScope, PlexEpisodeOriginal(direct: request) == original else { return .unconfirmedPlexStop }
        let finished = finishedReport
        guard finished != nil || (startedReporting && !isLoading && !seeking && prompt == nil) else { return .unconfirmedPlexStop }
        switch original {
        case .file(let file):
            guard verifiedPlexNextUpFile == file else { return .unconfirmedPlexStop }
        case .split(let split):
            let verified = isFinished ? finished?.plexSplitChild : stream?.verifiedSplitChild
            guard let verified, verified.rendition == split, !verified.isCapped else { return .unconfirmedPlexStop }
        }
        let subtitle = isFinished ? finishedPlexNextUpTracks?.subtitle : episodeTrackSelection.subtitle
        let report: Task<Bool, Never>?
        if isFinished {
            report = finished?.stop
        } else {
            stop()
            report = reportTask
        }
        guard await report?.value == true else { return .unconfirmedPlexStop }
        return .directOriginal(primarySubtitleOff: subtitle == .off)
    }

    var hasExplicitPlexTracks: Bool { hasExplicitPlexAudio || hasExplicitPlexEmbeddedSubtitle }

    private var hasExplicitPlexAudio: Bool {
        request.serverKind == .plex && request.trackSelection?.audioIndex != nil
    }

    var hasExplicitPlexEmbeddedSubtitle: Bool {
        request.serverKind == .plex && request.trackSelection?.plexEmbeddedSubtitle != nil
    }

    private var hasExplicitMultipartPlexTracks: Bool {
        request.serverKind == .plex && request.trackSelection?.plexMultipartFiles.isEmpty == false
    }

    private var canTranscode: Bool {
        request.activeRecording == nil && !forceTranscoding && request.requiredPlexNextUpFile == nil && request.requiredPlexCappedSplitEpisode == nil
            && request.requiredPlexDirectSplitEpisode == nil
            && !hasExplicitMultipartPlexTracks
            && !(hasExplicitPlexTracks && request.maxStreamingBitrate != nil)
            && request.serverURL != nil && request.localURL == nil
            && (stream?.method != "Transcode" || stream?.allowsLegacyVideoFallback == true)
    }

    private nonisolated static func fetchEdits(
        request: PlaybackRequest,
        stream: PlaybackServer.Stream
    ) async throws -> EdlPlaybackPolicy? {
        guard request.usesJellyfinEDL, !request.isLive, !request.isAudio,
              request.localURL == nil, let serverURL = request.serverURL else { return nil }
        return try await JellyfinEdlService(serverURL: serverURL, authorization: request.authorization)
            .load(itemID: request.itemID, mediaSourceID: stream.sourceID)
    }

    private struct PreparedItem {
        let playerItem: AVPlayerItem
        let certificate: CertificateProgressivePlayback?
        var hls: ProtectedHLSPlayback?
        var jellyfinExternalPGS: PreparedJellyfinExternalPGS?
        var jellyfinEmbeddedPGS: PreparedJellyfinEmbeddedPGS?
        var jellyfinNativeMovieEmbeddedText: NativeMediaTracks.EpisodeTrackMatch?
        var jellyfinNativeMovieAudio: NativeMediaTracks.EpisodeTrackMatch?
        #if os(iOS) || os(tvOS)
        var jellyfinHLSReplacementSubtitleOff: PreparedNativeSubtitleOff?
        var jellyfinNativeMovieSubtitleOff: PreparedNativeSubtitleOff?
        var jellyfinNativeMovieSidecar: (trackID: Int, cues: PlaybackSubtitleCues)?
        #endif
    }

    private struct PreparedJellyfinExternalPGS {
        let subtitle: PreparedSeriesPrimarySubtitle
        let audio: NativeMediaTracks.EpisodeTrackMatch?
    }

    private struct PreparedJellyfinEmbeddedPGS {
        let bitmap: (id: Int, timeline: PGSSubtitleTimeline)?
        let off: PreparedNativeSubtitleOff
    }

    private func prepareItem(for stream: PlaybackServer.Stream) async throws -> PreparedItem {
        if let hls = try await ProtectedHLSPlayback.prepare(url: stream.url, request: request) {
            return PreparedItem(playerItem: hls.item, certificate: nil, hls: hls)
        }
        let certificate = try CertificateProgressivePlayback(url: stream.url, method: stream.method,
                                                              isLive: request.isLive, serverURL: request.serverURL)
        return PreparedItem(playerItem: certificate?.item ?? AVPlayerItem(url: stream.url), certificate: certificate)
    }

    private func prepareNativeJellyfinStartup(using server: PlaybackServer, attempt: Int) async throws
        -> (stream: PlaybackServer.Stream, item: PreparedItem)? {
        if server.allowsExternalJellyfinPGS, let selection = request.trackSelection, selection.prefersNativeJellyfinExternalPGS {
            return try await prepareJellyfinExternalPGS(selection, using: server, attempt: attempt)
        }
        #if os(iOS)
        let offersEmbeddedPGS = UIDevice.current.userInterfaceIdiom == .phone
        #else
        let offersEmbeddedPGS = true
        #endif
        if offersEmbeddedPGS, !startsPaused, request.cinemaPreroll == nil,
           let selection = request.trackSelection, let bitmap = selection.embeddedJellyfinPGS {
            return try await prepareJellyfinEmbeddedPGS(bitmap, selection: selection, using: server, attempt: attempt)
        }
        #if os(iOS) || os(tvOS)
        if let selection = request.trackSelection {
            let episodeExternalText = request.nativeJellyfinEpisodeExternalText
            let sidecar = selection.nativeJellyfinMovieSidecar ?? episodeExternalText?.subtitle
            let embedded = selection.nativeJellyfinMovieEmbeddedText
            let audio = selection.nativeJellyfinMovieAudio ?? episodeExternalText?.audio
            if selection.prefersNativeJellyfinMovieSubtitleOff || sidecar != nil || embedded != nil || audio != nil {
                return try await prepareJellyfinNativeSelectedTracks(selection, sidecar: sidecar, embedded: embedded,
                                                                     audio: audio, using: server, attempt: attempt)
            }
        }
        #endif
        guard request.trackSelection?.prefersNativeJellyfinSeriesSubtitle == true,
              let startup = request.jellyfinSeriesPrimarySubtitleStartup else { return nil }
        let stream: PlaybackServer.Stream
        do {
            stream = try await server.resolve(preferringNativeJellyfinSubtitle: true)
        } catch {
            try Task.checkCancellation()
            return nil
        }
        guard generation == attempt, !Task.isCancelled,
              case .embedded(let identity) = startup.resolve(for: request, in: stream)?.selection,
              let item = try? await prepareItem(for: stream),
              await NativeMediaTracks.matchingEpisodeTrack(identity, kind: .legible, in: item.playerItem.asset) != nil,
              generation == attempt, !Task.isCancelled else {
            release(stream: stream, from: server)
            try Task.checkCancellation()
            return nil
        }
        return (stream, item)
    }

    #if os(iOS) || os(tvOS)
    private func prepareJellyfinNativeSelectedTracks(
        _ selection: PlaybackTrackSelection, sidecar: PlaybackSubtitleTrack?, embedded: JellyfinMovieEmbeddedText?,
        audio: JellyfinMovieNativeAudio?, using server: PlaybackServer, attempt: Int
    ) async throws -> (stream: PlaybackServer.Stream, item: PreparedItem)? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        let allowsAlternateTracks = selection.hasNativeAlternateJellyfinMovieTracks(parentID: request.itemID,
                                                                                      sourceID: request.mediaSourceID)
        let usesEpisodeExternalText = request.nativeJellyfinEpisodeExternalText.map {
            $0.subtitle == sidecar && $0.audio == audio
        } == true
        guard request.serverKind == .jellyfin,
              (request.isMovie && !request.isEpisode) || usesEpisodeExternalText, !request.isAudio, !request.isLive, !startsPaused,
              request.localURL == nil, request.activeRecording == nil, request.cinemaPreroll == nil,
              !request.userID.isEmpty, !request.accessToken.isEmpty, !request.authorization.isEmpty,
              (selection.audioIndex == nil && (selection.subtitles == .off || sidecar != nil || embedded != nil)) || audio != nil,
              let sourceID = selection.sourceID, request.mediaSourceID == sourceID,
              sourceID.caseInsensitiveCompare(request.itemID) == .orderedSame || allowsAlternateTracks else { return nil }

        let resolved: PlaybackServer.Stream
        do {
            resolved = try await server.resolve(preferringNativeJellyfinSubtitle: true)
        } catch {
            try Task.checkCancellation()
            if allowsAlternateTracks || sidecar != nil || embedded != nil || audio != nil { throw error }
            return nil
        }
        if attempt == generation, !Task.isCancelled,
           let resolvedSource = resolved.sourceID, resolvedSource.caseInsensitiveCompare(sourceID) == .orderedSame,
           resolved.method == "DirectPlay", !resolved.usesServerEncoder,
           ["MP4", "MOV"].contains(resolved.information?.container ?? "") {
            func loadCue(_ track: PlaybackSubtitleTrack) async throws -> (trackID: Int, cues: PlaybackSubtitleCues) {
                guard resolved.externalSubtitles.filter({ $0.id == track.id }) == [track],
                      PlaybackHTTP.sameOrigin(server.baseURL, resolved.url) else {
                    throw JellyfinMovieTrackFailure.subtitleUnavailable
                }
                let client = PlaybackSubtitleClient(baseURL: server.baseURL, authorization: request.authorization,
                                                   itemID: request.itemID, mediaSourceID: resolvedSource)
                do {
                    let cues = try await client.loadExactText(
                        trackID: track.id, preservesPortableEmphasis: preservesJellyfinPortableEmphasis(track, in: resolved)
                    )
                    guard !usesEpisodeExternalText || !cues.isEmpty else { throw JellyfinMovieTrackFailure.subtitleUnavailable }
                    return (track.id, cues)
                } catch {
                    try Task.checkCancellation()
                    throw JellyfinMovieTrackFailure.subtitleUnavailable
                }
            }
            let standaloneCue: (trackID: Int, cues: PlaybackSubtitleCues)?
            if let sidecar, audio == nil {
                standaloneCue = try await loadCue(sidecar)
            } else {
                standaloneCue = nil
            }
            if attempt == generation, !Task.isCancelled,
               embedded?.hasUniqueNativeIdentity(in: resolved.information?.subtitles ?? []) != false,
               audio?.hasUniqueNativeLanguage(in: resolved.information?.audio ?? []) != false,
               var item = try? await prepareItem(for: resolved) {
                let audioMatch: NativeMediaTracks.EpisodeTrackMatch? = if let audio {
                    await NativeMediaTracks.matchingEpisodeTrack(audio.identity, kind: .audible, in: item.playerItem.asset,
                                                                 requiresUniqueLanguage: true)
                } else { nil }
                let captionMatch: NativeMediaTracks.EpisodeTrackMatch? = if let embedded {
                    await NativeMediaTracks.matchingEpisodeTrack(embedded.identity, kind: .legible, in: item.playerItem.asset)
                } else { nil }
                let needsOff = selection.subtitles == .off || sidecar != nil
                let off = needsOff ? await PreparedNativeSubtitleOff(asset: item.playerItem.asset) : nil
                if attempt == generation, !Task.isCancelled,
                   audio == nil || audioMatch != nil, embedded == nil || captionMatch != nil,
                   !needsOff || off?.apply(to: item.playerItem) == true {
                    if let audioMatch { item.playerItem.select(audioMatch.option, in: audioMatch.group) }
                    if let captionMatch { item.playerItem.select(captionMatch.option, in: captionMatch.group) }
                    let selection = item.playerItem.currentMediaSelection
                    if audioMatch.map({ selection.selectedMediaOption(in: $0.group) == $0.option }) != false,
                       captionMatch.map({ selection.selectedMediaOption(in: $0.group) == $0.option }) != false {
                        if let sidecar, audio != nil {
                            item.jellyfinNativeMovieSidecar = try await loadCue(sidecar)
                        } else {
                            item.jellyfinNativeMovieSidecar = standaloneCue
                        }
                        if attempt == generation, !Task.isCancelled {
                            item.jellyfinNativeMovieAudio = audioMatch
                            item.jellyfinNativeMovieEmbeddedText = captionMatch
                            item.jellyfinNativeMovieSubtitleOff = off
                            return (resolved, item)
                        }
                    }
                }
            }
        }

        // Retire an unused HLS plan before negotiating the original explicit server choice.
        let released = await Task { await server.release(resolved, requiresAcceptedEncoderRelease: true) }.value
        try Task.checkCancellation()
        guard attempt == generation else { throw CancellationError() }
        guard released else {
            if sidecar != nil || embedded != nil || audio != nil { throw JellyfinMovieTrackFailure.unusedEncoder }
            throw PlaybackFailure("Jellyfin did not confirm the unused playback session ended.")
        }
        return nil
    }
    #endif

    private func prepareJellyfinEmbeddedPGS(
        _ choice: PlaybackTrackSelection.EmbeddedJellyfinPGS, selection: PlaybackTrackSelection,
        using server: PlaybackServer, attempt: Int
    ) async throws -> (stream: PlaybackServer.Stream, item: PreparedItem)? {
        enum NativeSubtitleUnavailable: Error { case fallback }

        guard request.serverKind == .jellyfin, !request.isAudio, !request.isLive, request.localURL == nil,
              let sourceID = selection.sourceID, request.mediaSourceID == sourceID,
              !request.userID.isEmpty, !request.accessToken.isEmpty, !request.authorization.isEmpty else {
            throw PlaybackFailure("The selected subtitle is unavailable.")
        }
        let resolved = try await server.resolve(jellyfinBitmapSelection: .off)
        do {
            try Task.checkCancellation()
            guard attempt == generation else { throw CancellationError() }
            guard resolved.sourceID?.caseInsensitiveCompare(sourceID) == .orderedSame,
                  let information = resolved.information else {
                throw PlaybackFailure("The selected edition is unavailable.")
            }
            guard resolved.jellyfinBitmapSelection == .off, !resolved.hasEncodedJellyfinSubtitle,
                  !resolved.jellyfinBitmapTracks.isEmpty else {
                throw PlaybackFailure("The selected subtitle is unavailable.")
            }
            #if os(iOS)
            guard ["MKV", "MATROSKA"].contains(information.container ?? ""), resolved.sessionID?.isEmpty == false,
                  resolved.url.pathExtension.lowercased() == "m3u8" else {
                throw PlaybackFailure("The selected edition is unavailable.")
            }
            #endif
            if let id = selection.audioIndex, information.audio.filter({ $0.id == id }).count != 1 {
                throw PlaybackFailure("The selected audio track is unavailable.")
            }

            let expected: PlaybackInformation.Track?
            let carriesEpisodeSelection: Bool
            switch choice {
            case .off:
                guard selection.subtitles == .off else { throw PlaybackFailure("The selected subtitle is unavailable.") }
                expected = nil
                carriesEpisodeSelection = false
            case .track(let track):
                guard selection.subtitles == .track(track.id) else { throw PlaybackFailure("The selected subtitle is unavailable.") }
                expected = track
                carriesEpisodeSelection = false
            case .episode(let track):
                guard request.isEpisode, selection.subtitles == .off else { throw PlaybackFailure("The selected subtitle is unavailable.") }
                expected = track
                carriesEpisodeSelection = true
            }
            let bitmap: (id: Int, timeline: PGSSubtitleTimeline)?
            if let expected {
                let matches = information.subtitles.filter { $0.id == expected.id }
                guard matches.count == 1, let actual = matches.first,
                      actual.isExternal == false, actual.codec == "PGS", actual.isForced == expected.isForced,
                      actual.language == expected.language,
                      (actual.title ?? actual.displayTitle) == (expected.title ?? expected.displayTitle),
                      let client = jellyfinPGSClient(for: resolved) else {
                    throw PlaybackFailure("The selected subtitle is unavailable.")
                }
                let timeline: PGSSubtitleTimeline?
                #if os(iOS)
                do {
                    timeline = try await client.loadPGS(trackID: actual.id)
                } catch MediaServerError.http(404) {
                    guard carriesEpisodeSelection else { throw NativeSubtitleUnavailable.fallback }
                    timeline = nil
                }
                #else
                timeline = try? await client.loadPGS(trackID: actual.id)
                #endif
                try Task.checkCancellation()
                guard attempt == generation else { throw CancellationError() }
                if timeline == nil, !carriesEpisodeSelection { throw NativeSubtitleUnavailable.fallback }
                bitmap = timeline.map { (actual.id, $0) }
            } else {
                bitmap = nil
            }
            var item = try await prepareItem(for: resolved)
            let off = await PreparedNativeSubtitleOff(asset: item.playerItem.asset)
            try Task.checkCancellation()
            guard attempt == generation else { throw CancellationError() }
            if let off {
                item.jellyfinEmbeddedPGS = .init(bitmap: bitmap, off: off)
            } else if !carriesEpisodeSelection {
                throw NativeSubtitleUnavailable.fallback
            }
            return (resolved, item)
        } catch {
            // A cancelled startup still owns its unused server plan.
            #if os(iOS)
            let released = await Task { await server.release(resolved, requiresAcceptedEncoderRelease: true) }.value
            #else
            _ = await Task { await server.release(resolved) }.value
            #endif
            if error is NativeSubtitleUnavailable {
                try Task.checkCancellation()
                guard attempt == generation else { throw CancellationError() }
                #if os(iOS)
                guard released else { throw PlaybackFailure("Jellyfin did not confirm the unused playback session ended.") }
                #endif
                return nil
            }
            throw error
        }
    }

    private func prepareJellyfinExternalPGS(_ selection: PlaybackTrackSelection, using server: PlaybackServer,
                                            attempt: Int) async throws -> (stream: PlaybackServer.Stream, item: PreparedItem)? {
        guard request.serverKind == .jellyfin, !request.isAudio, !request.isLive, request.localURL == nil,
              !request.userID.isEmpty, !request.accessToken.isEmpty, !request.authorization.isEmpty,
              let sourceID = selection.sourceID, request.mediaSourceID == sourceID else {
            throw PlaybackFailure("The selected subtitle is unavailable.")
        }
        let resolved = try await server.resolve(preferringNativeJellyfinSubtitle: true)
        var keepsStream = false
        defer { if !keepsStream { release(stream: resolved, from: server) } }
        try Task.checkCancellation()
        guard attempt == generation else { throw CancellationError() }
        guard resolved.sourceID?.caseInsensitiveCompare(sourceID) == .orderedSame,
              let information = resolved.information else {
            throw PlaybackFailure("The selected edition is unavailable.")
        }
        let advertisedSidecars = information.subtitles.filter { $0.isExternal == true && $0.codec == "PGS" }
        let subtitleIndex = selection.subtitles.serverIndex
        if let subtitleIndex, subtitleIndex >= 0 {
            guard information.subtitles.filter({ $0.id == subtitleIndex }).count == 1,
                  advertisedSidecars.contains(where: { $0.id == subtitleIndex }) else {
                throw PlaybackFailure("The selected subtitle is unavailable.")
            }
        } else {
            guard selection.subtitles == .off, !advertisedSidecars.isEmpty else {
                throw PlaybackFailure("The selected subtitle is unavailable.")
            }
        }
        let requestedAudio = information.audio.filter { $0.id == selection.audioIndex }
        if selection.audioIndex != nil, requestedAudio.count != 1 {
            throw PlaybackFailure("The selected audio track is unavailable.")
        }
        guard resolved.method == "DirectPlay" else { return nil }
        #if os(iOS)
        // The negotiated original can use a MOV alias for the MP4 described in Details.
        guard resolved.externalSubtitles.contains(where: \.isExternalPGSSidecar) else { return nil }
        #endif
        var item = try await prepareItem(for: resolved)
        let subtitle: PreparedSeriesPrimarySubtitle
        if let subtitleIndex, subtitleIndex >= 0 {
            guard resolved.externalSubtitles.contains(where: { $0.id == subtitleIndex && $0.isExternalPGSSidecar }) else {
                throw PlaybackFailure("The selected subtitle is unavailable.")
            }
            subtitle = .external(subtitleIndex)
        } else {
            guard let off = await PreparedNativeSubtitleOff(asset: item.playerItem.asset) else { return nil }
            subtitle = .off(off)
        }
        let audio: NativeMediaTracks.EpisodeTrackMatch?
        if let chosen = requestedAudio.first {
            guard let identity = PlaybackEpisodeTrackIdentity(language: chosen.language, title: chosen.title ?? chosen.displayTitle),
                  let match = await NativeMediaTracks.matchingEpisodeTrack(identity, kind: .audible, in: item.playerItem.asset) else {
                return nil
            }
            audio = match
        } else {
            audio = nil
        }
        try Task.checkCancellation()
        guard attempt == generation else { throw CancellationError() }
        item.jellyfinExternalPGS = .init(subtitle: subtitle, audio: audio)
        keepsStream = true
        return (resolved, item)
    }

    private func replaceNativeItem(with item: PreparedItem?) {
        let previous = certificatePlayback
        let previousHLS = protectedHLS
        certificatePlayback = item?.certificate
        protectedHLS = item?.hls
        player.allowsExternalPlayback = certificatePlayback == nil && protectedHLS == nil
        restoreAutomaticPlexMediaSelection()
        if disablesAutomaticMediaSelectionForJellyfinStartupSubtitle {
            player.appliesMediaSelectionCriteriaAutomatically = true
            disablesAutomaticMediaSelectionForJellyfinStartupSubtitle = false
        }
        #if os(tvOS)
        tvDirectJellyfinEpisodeStepAudio = nil
        tvDirectJellyfinEpisodeStepEmbeddedText = nil
        if let playerItem = item?.playerItem, request.serverKind == .jellyfin, request.serverURL != nil,
           request.localURL == nil, !request.isAudio, !request.isLive, !startsPaused, !request.title.isEmpty {
            // AVKit publishes the item's metadata and owns the transport and Now Playing session.
            let title = AVMutableMetadataItem()
            title.identifier = .commonIdentifierTitle
            title.value = request.title as NSString
            title.extendedLanguageTag = "und"
            playerItem.externalMetadata.append(title)
        }
        #endif
        #if os(iOS)
        automaticCreditsLandedItem = nil
        manualMarkerSeekID = nil
        markerSeekFence = nil
        markerState.clearSeekPromptFence()
        #endif
        player.replaceCurrentItem(with: item?.playerItem)
        previous?.cancelRequests()
        previousHLS?.close()
    }

    private func install(stream: PlaybackServer.Stream, policy: EdlPlaybackPolicy?, initialTime: Double, attempt: Int,
                         preparedItem: PreparedItem? = nil, autoplay: Bool? = nil,
                         restoresSeriesPrimarySubtitle: Bool = false) async {
        isLoading = true
        let shouldPlay = autoplay ?? !startsPaused
        #if os(iOS)
        jellyfinHLSWantsPlayback = shouldPlay
        #endif
        timeline = PlaybackTimeline(policy: policy, offset: stream.partOffset, duration: stream.runtime)
        let position = timeline.resolve(mediaTime: request.isLive ? 0 : initialTime)
        if position.isFinished {
            beginReporting(at: position.mediaTime)
            finish(at: position.mediaTime)
            return
        }
        let prepared: PreparedItem
        let preplaySubtitle: PlexSubtitleSelection?
        let preplayAudio: PlexAudioSelection?
        let carriedAudio: NativeMediaTracks.EpisodeTrackMatch?
        let episodeEmbedded: (match: NativeMediaTracks.EpisodeTrackMatch, carriesChoice: Bool)?
        let carriedSubtitleOff: PreparedNativeSubtitleOff?
        let plexEpisodeTracks = permitsPlexEpisodeTracks(for: stream) ? pendingPlexEpisodeTracks : nil
        let carriesDirectSplitOff = pendingPlexEpisodeTracks?.subtitle == .off && permitsDirectSplitSubtitleOff(for: stream)
        let carriesCappedOff = request.requiredPlexNextUpSubtitleOff && request.requiredPlexNextUpFile != nil
            && permitsCappedPlexSubtitleSelection(for: stream)
        do {
            if let preparedItem { prepared = preparedItem }
            else { prepared = try await prepareItem(for: stream) }
            preplaySubtitle = try await preferredPlexSubtitle(for: stream, in: prepared.playerItem.asset)
            preplayAudio = try await preferredPlexAudio(stream.preferredPlexAudio, in: prepared.playerItem.asset)
            if let audio = plexEpisodeTracks?.audio {
                carriedAudio = await NativeMediaTracks.matchingEpisodeTrack(audio, kind: .audible, in: prepared.playerItem.asset)
            } else {
                carriedAudio = nil
            }
            episodeEmbedded = await plexEpisodeEmbeddedSelection(plexEpisodeTracks?.subtitle, stream: stream,
                                                                  asset: prepared.playerItem.asset)
            carriedSubtitleOff = plexEpisodeTracks?.subtitle == .off || carriesCappedOff || carriesDirectSplitOff
                ? await PreparedNativeSubtitleOff(asset: prepared.playerItem.asset) : nil
        } catch {
            guard attempt == generation, !Task.isCancelled else { return }
            isLoading = false
            prompt = .playback(error.localizedDescription, canTranscode: canTranscode)
            return
        }
        let resolvedSeriesSubtitle = restoresSeriesPrimarySubtitle && prepared.jellyfinEmbeddedPGS == nil
            ? request.jellyfinSeriesPrimarySubtitleStartup?.resolve(for: request, in: stream) : nil
        let verifiesEpisodeStepEmbeddedText = request.jellyfinSeriesPrimarySubtitleStartup?.verifiesEpisodeStepEmbeddedText == true
        let seriesSubtitle: PreparedSeriesPrimarySubtitle? = if let selected = prepared.jellyfinExternalPGS?.subtitle {
            selected
        } else {
            await PreparedSeriesPrimarySubtitle(resolvedSeriesSubtitle?.selection, asset: prepared.playerItem.asset,
                                                requiresUniqueLanguage: verifiesEpisodeStepEmbeddedText)
        }
        let carriesEpisodeStepOff = resolvedSeriesSubtitle?.selection == .off
            && request.jellyfinSeriesPrimarySubtitleStartup?.isVerifiedEpisodeStep == true
        let directEpisodeTextCues: PlaybackSubtitleCues? = if carriesEpisodeStepOff, seriesSubtitle != nil,
            let track = resolvedSeriesSubtitle?.directEpisodeText,
            let scope = jellyfinDirectEpisodeTextScope(for: track, in: stream) {
            try? await PlaybackSubtitleClient(baseURL: scope.serverURL, authorization: request.authorization,
                                               itemID: scope.itemID, mediaSourceID: scope.sourceID).loadExactText(trackID: track.id)
        } else { nil }
        let seriesAudio: NativeMediaTracks.EpisodeTrackMatch?
        let verifiesEpisodeStepAudio = request.jellyfinSeriesAudioStartup?.isVerifiedEpisodeStep == true
        if restoresSeriesPrimarySubtitle, let identity = request.jellyfinSeriesAudioStartup?.resolve(for: request, in: stream) {
            seriesAudio = await NativeMediaTracks.matchingEpisodeTrack(
                identity, kind: .audible, in: prepared.playerItem.asset, requiresUniqueLanguage: verifiesEpisodeStepAudio
            )
        } else {
            seriesAudio = nil
        }
        #if os(iOS) || os(tvOS)
        let hlsAudioSubtitleOff: PreparedNativeSubtitleOff?
        if let preparedOff = prepared.jellyfinHLSReplacementSubtitleOff {
            hlsAudioSubtitleOff = preparedOff
        } else if request.trackSelection?.subtitles == .off,
                  server?.jellyfinHLSAudio(in: stream) != nil {
            hlsAudioSubtitleOff = await PreparedNativeSubtitleOff(asset: prepared.playerItem.asset)
        } else {
            hlsAudioSubtitleOff = nil
        }
        let restoresHLSAudioSubtitleOff = hlsAudioSubtitleOff != nil
        let explicitlyStartsWithSubtitlesOff = restoresHLSAudioSubtitleOff || prepared.jellyfinNativeMovieSubtitleOff != nil
            || (carriesEpisodeStepOff && seriesSubtitle != nil)
        #else
        let explicitlyStartsWithSubtitlesOff = false
        #endif
        #if os(iOS) || os(tvOS)
        let externalSubRip: PlaybackSubtitleCues? = if restoresSeriesPrimarySubtitle, restoresHLSAudioSubtitleOff,
            let expected = request.trackSelection?.jellyfinExternalSubRip {
            await loadJellyfinHLSExternalSubRip(expected, from: stream)
        } else { nil }
        let startupEpisodePGS = request.trackSelection?.jellyfinEpisodeStepHLS?.primaryEmbeddedPGS
        let episodeBitmap: PGSSubtitleTimeline? = if restoresSeriesPrimarySubtitle, restoresHLSAudioSubtitleOff,
            let expected = startupEpisodePGS {
            await loadJellyfinHLSEpisodeStepPGS(expected, from: stream)
        } else { nil }
        #endif
        let appliesStartupSubtitle = seriesSubtitle != nil || prepared.jellyfinEmbeddedPGS != nil
            || explicitlyStartsWithSubtitlesOff || prepared.jellyfinNativeMovieEmbeddedText != nil
        guard attempt == generation, !Task.isCancelled else { return }
        pendingPlexEpisodeTracks = nil
        let item = prepared.playerItem
        let appliesRememberedNativeSubtitle = request.trackSelection?.prefersNativeJellyfinSeriesSubtitle == true
        var restoreAutomaticSubtitleSelection = false
        if appliesRememberedNativeSubtitle || verifiesEpisodeStepEmbeddedText,
           case .embedded(let track) = seriesSubtitle {
            // Load the intrinsic option before attaching the item so its first EDL seek can decode the cue.
            item.select(track.option, in: track.group)
            if appliesRememberedNativeSubtitle, player.appliesMediaSelectionCriteriaAutomatically {
                restoreAutomaticSubtitleSelection = true
            }
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: request.isAudio ? .default : .moviePlayback)
        replaceNativeItem(with: prepared)
        if restoreAutomaticSubtitleSelection {
            disablesAutomaticMediaSelectionForJellyfinStartupSubtitle = true
            player.appliesMediaSelectionCriteriaAutomatically = false
        }
        preparePlexEmbeddedSubtitle(preplaySubtitle, in: item)
        if allowsVideoPlaybackSpeed {
            player.defaultRate = videoSpeedSelection.speed.rawValue
        }
        externalSubtitleTracks = stream.externalSubtitles
        updateBurnedSubtitleControls(for: stream)
        if request.requiredPlexNextUpEmbedded != nil, let identity = stream.verifiedCappedPlexEmbeddedSubtitle {
            recordedCappedPlexSubtitle = .plexEmbedded(identity)
        }
        if case let .track(identity) = plexEpisodeTracks?.subtitle, let part = plexEpisodeSubtitlePart(in: stream),
           let chosen = PlexSubtitleStream.matchingEpisodeSRT(identity, in: part.subtitles), externalSubtitleTracks.contains(chosen) {
            selectExternalSubtitle(chosen.id, mode: .plexEpisode(fallback: stream.preferredExternalSubtitle))
        } else if carriedSubtitleOff == nil, permitsCappedPlexSubtitleSelection(for: stream),
                  let chosen = stream.nextUpPlexExternalSubtitle, externalSubtitleTracks.contains(chosen) {
            selectExternalSubtitle(chosen.id, mode: .plexEpisode(fallback: stream.preferredExternalSubtitle))
        } else if carriedSubtitleOff == nil, episodeEmbedded == nil, !stream.usesPlexPreplaySubtitle,
                  !appliesStartupSubtitle, let preferred = stream.preferredExternalSubtitle {
            selectExternalSubtitle(preferred)
        }
        loadPlaybackInformation(from: item, stream: stream, attempt: attempt)
        observe(item: item, explicitlyStartsWithSubtitlesOff: explicitlyStartsWithSubtitlesOff)
        watchLiveStream(stream, autoplay: shouldPlay)

        let hasPreplayTracks = stream.usesPlexPreplaySubtitle || preplayAudio != nil
        let startupAudio = carriedAudio ?? prepared.jellyfinExternalPGS?.audio ?? seriesAudio ?? prepared.jellyfinNativeMovieAudio
        let appliesStartupTracks = hasPreplayTracks || startupAudio != nil || episodeEmbedded != nil || carriedSubtitleOff != nil
            || appliesStartupSubtitle
        if position.playerTime > 0 || appliesStartupTracks {
            await seek(to: position, autoplay: shouldPlay && !appliesStartupTracks)
            guard attempt == generation, !Task.isCancelled else { return }
        } else {
            setEditMute(position.isMuted)
            if shouldPlay { player.play() }
        }

        guard prompt == nil else { return }
        if hasPreplayTracks {
            do { try applyPlexPreplayTracks(audio: preplayAudio, subtitle: preplaySubtitle, in: item) }
            catch {
                replaceNativeItem(with: nil)
                isLoading = false
                prompt = .playback(error.localizedDescription, canTranscode: canTranscode)
                return
            }
            if stream.usesPlexPreplaySubtitle, let preferred = stream.preferredExternalSubtitle { selectExternalSubtitle(preferred) }
        }
        if let carriedSubtitleOff {
            let applied = carriesCappedOff || carriesDirectSplitOff
                ? applyExplicitPlexEmbeddedSelection { carriedSubtitleOff.apply(to: item) }
                : carriedSubtitleOff.apply(to: item)
            if applied {
                if carriesCappedOff { recordedCappedPlexSubtitle = .off }
                else if carriesDirectSplitOff { keepsDirectSplitPrimarySubtitlesOff = true }
                else { recordedEpisodeTracks.subtitle = .off }
                mediaTracks.synchronizeSelection(for: item)
            } else if let preferred = stream.preferredExternalSubtitle {
                selectExternalSubtitle(preferred)
            }
        }
        if let startupAudio {
            item.select(startupAudio.option, in: startupAudio.group)
            let selected = item.currentMediaSelection.selectedMediaOption(in: startupAudio.group) == startupAudio.option
            if prepared.jellyfinNativeMovieAudio != nil, !selected {
                isLoading = false
                prompt = .playback(String(localized: "The selected audio track is unavailable."), canTranscode: canTranscode)
                return
            }
            #if os(tvOS)
            if selected, carriedAudio != nil { recordedEpisodeTracks.audio = startupAudio.identity }
            if selected, verifiesEpisodeStepAudio, seriesAudio != nil { tvDirectJellyfinEpisodeStepAudio = startupAudio.identity }
            #else
            if selected, carriedAudio != nil || (verifiesEpisodeStepAudio && seriesAudio != nil) {
                recordedEpisodeTracks.audio = startupAudio.identity
            }
            #endif
            mediaTracks.synchronizeSelection(for: item)
        }
        if let episodeEmbedded {
            let match = episodeEmbedded.match
            let applied = applyExplicitPlexEmbeddedSelection {
                item.select(match.option, in: match.group)
                return item.currentMediaSelection.selectedMediaOption(in: match.group) == match.option
            }
            if applied {
                if episodeEmbedded.carriesChoice { recordedEpisodeTracks.subtitle = .plexEmbedded(match.identity) }
                mediaTracks.synchronizeSelection(for: item)
            } else if let preferred = stream.preferredExternalSubtitle {
                selectExternalSubtitle(preferred)
            }
        }
        if let seriesSubtitle, attempt == generation, player.currentItem === item, !Task.isCancelled {
            let carriesChoice = resolvedSeriesSubtitle?.carriesChoice == true
            switch seriesSubtitle {
            case .off(let off):
                if carriesEpisodeStepOff, player.appliesMediaSelectionCriteriaAutomatically {
                    disablesAutomaticMediaSelectionForJellyfinStartupSubtitle = true
                    player.appliesMediaSelectionCriteriaAutomatically = false
                }
                if off.apply(to: item) {
                    if let track = resolvedSeriesSubtitle?.directEpisodeText, let cues = directEpisodeTextCues,
                       !cues.isEmpty, jellyfinDirectEpisodeTextScope(for: track, in: stream) != nil {
                        selectedExternalSubtitle = track.id
                        setExternalSubtitle(cues)
                        verifiedJellyfinDirectEpisodeText = track
                    } else if carriesChoice {
                        rememberEpisodeSubtitle(.off)
                    }
                    mediaTracks.synchronizeSelection(for: item)
                }
            case .embedded(let track):
                if verifiesEpisodeStepEmbeddedText, player.appliesMediaSelectionCriteriaAutomatically {
                    // The startup seek has resolved Automatic audio before applying the verified caption.
                    disablesAutomaticMediaSelectionForJellyfinStartupSubtitle = true
                    player.appliesMediaSelectionCriteriaAutomatically = false
                }
                item.select(track.option, in: track.group)
                if carriesChoice, item.currentMediaSelection.selectedMediaOption(in: track.group) == track.option {
                    rememberJellyfinStartupEmbeddedSubtitle(track.identity, verifiesEpisodeStep: verifiesEpisodeStepEmbeddedText)
                }
                mediaTracks.synchronizeSelection(for: item)
                if restoreAutomaticSubtitleSelection || verifiesEpisodeStepEmbeddedText {
                    let clock = item.currentTime()
                    _ = await item.seek(to: clock, toleranceBefore: .zero, toleranceAfter: .zero)
                    guard attempt == generation, player.currentItem === item, !Task.isCancelled else { return }
                    if verifiesEpisodeStepEmbeddedText, item.currentMediaSelection.selectedMediaOption(in: track.group) != track.option {
                        rememberJellyfinStartupEmbeddedSubtitle(nil, verifiesEpisodeStep: true)
                        if disablesAutomaticMediaSelectionForJellyfinStartupSubtitle {
                            disablesAutomaticMediaSelectionForJellyfinStartupSubtitle = false
                            player.appliesMediaSelectionCriteriaAutomatically = true
                        }
                        mediaTracks.synchronizeSelection(for: item)
                    }
                }
            case .external(let id):
                selectExternalSubtitle(id, explicitly: carriesChoice || prepared.jellyfinExternalPGS != nil)
            }
        }
        if let prepared = prepared.jellyfinEmbeddedPGS, attempt == generation, player.currentItem === item, !Task.isCancelled {
            if prepared.off.apply(to: item) {
                if let bitmap = prepared.bitmap {
                    selectedExternalSubtitle = bitmap.id
                    setExternalSubtitle(nil, bitmap: bitmap.timeline)
                }
                mediaTracks.synchronizeSelection(for: item)
            } else {
                subtitleError = String(localized: "The selected subtitle is unavailable.")
            }
        }
        #if os(iOS) || os(tvOS)
        if prepared.jellyfinNativeMovieSubtitleOff != nil || prepared.jellyfinNativeMovieEmbeddedText != nil,
           player.appliesMediaSelectionCriteriaAutomatically {
            // Let the startup seek resolve Automatic audio before applying the deliberate subtitle.
            disablesAutomaticMediaSelectionForJellyfinStartupSubtitle = true
            player.appliesMediaSelectionCriteriaAutomatically = false
        }
        if let embedded = prepared.jellyfinNativeMovieEmbeddedText {
            item.select(embedded.option, in: embedded.group)
            let clock = item.currentTime()
            // Decode the selected legible option at the original EDL position before starting playback.
            _ = await item.seek(to: clock, toleranceBefore: .zero, toleranceAfter: .zero)
            guard attempt == generation, player.currentItem === item, !Task.isCancelled else { return }
            guard item.currentMediaSelection.selectedMediaOption(in: embedded.group) == embedded.option else {
                isLoading = false
                prompt = .playback(String(localized: "The selected subtitle is unavailable."), canTranscode: canTranscode)
                return
            }
            mediaTracks.synchronizeSelection(for: item)
        }
        if let off = prepared.jellyfinNativeMovieSubtitleOff ?? hlsAudioSubtitleOff {
            if off.apply(to: item) {
                if let sidecar = prepared.jellyfinNativeMovieSidecar {
                    selectedExternalSubtitle = sidecar.trackID
                    setExternalSubtitle(sidecar.cues)
                    if let track = request.nativeJellyfinEpisodeExternalText?.subtitle,
                       track.id == sidecar.trackID,
                       jellyfinDirectEpisodeTextScope(for: track, in: stream) != nil {
                        verifiedJellyfinDirectEpisodeText = track
                    }
                } else if let externalSubRip, let sidecar = request.trackSelection?.jellyfinExternalSubRip,
                          let identity = sidecar.episodeIdentity {
                    selectedExternalSubtitle = sidecar.id
                    rememberEpisodeSubtitle(.track(identity))
                    setExternalSubtitle(externalSubRip)
                    if request.trackSelection?.jellyfinEpisodeStepHLS != nil {
                        verifiedJellyfinHLSPrimarySubRip = sidecar
                    }
                }
                if let episodeBitmap, let startupEpisodePGS {
                    selectedExternalSubtitle = startupEpisodePGS.id
                    setExternalSubtitle(nil, bitmap: episodeBitmap)
                }
                mediaTracks.synchronizeSelection(for: item)
            } else if prepared.jellyfinHLSReplacementSubtitleOff != nil || prepared.jellyfinNativeMovieSubtitleOff != nil {
                isLoading = false
                prompt = .playback(String(localized: "The selected subtitle is unavailable."), canTranscode: false)
                return
            }
        }
        if let audio = prepared.jellyfinNativeMovieAudio,
           prepared.jellyfinNativeMovieEmbeddedText != nil || prepared.jellyfinNativeMovieSidecar != nil {
            guard item.currentMediaSelection.selectedMediaOption(in: audio.group) == audio.option else {
                isLoading = false
                prompt = .playback(String(localized: "The selected audio track is unavailable."), canTranscode: canTranscode)
                return
            }
            if request.nativeJellyfinEpisodeExternalText?.audio?.identity == audio.identity {
                recordedEpisodeTracks.audio = audio.identity
            }
        }
        #endif
        if shouldPlay && appliesStartupTracks { player.play() }
        isLoading = false
        if request.isLive { refreshLiveTVTimeShift() }
        playbackStarted(at: currentMediaTime)
        loadMarkers(attempt: attempt)
        loadNavigation(for: item.asset, stream: stream, attempt: attempt)
    }

    #if os(iOS) || os(tvOS)
    private var offersJellyfinHLSExternalSubRipHandoff: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        true
        #endif
    }

    private func loadJellyfinHLSExternalSubRip(_ expected: PlaybackSubtitleTrack, from stream: PlaybackServer.Stream)
        async -> PlaybackSubtitleCues? {
        guard offersJellyfinHLSExternalSubRipHandoff, request.isEpisode,
              let selection = request.trackSelection, selection.subtitles == .off,
              let source = selection.sourceID, let resolvedSource = stream.sourceID,
              resolvedSource.caseInsensitiveCompare(source) == .orderedSame,
              request.mediaSourceID == source, !stream.hasEncodedJellyfinSubtitle,
              let menu = server?.jellyfinHLSAudio(in: stream), selection.audioIndex == nil || menu.selected == selection.audioIndex,
              expected.isJellyfinExternalSubRip,
              stream.information?.subtitles.filter({ $0.id == expected.id }).count == 1,
              stream.externalSubtitles.filter({ $0.id == expected.id }) == [expected],
              let server, let serverURL = request.serverURL, PlaybackHTTP.sameOrigin(serverURL, server.baseURL) else { return nil }
        if selection.jellyfinEpisodeStepHLS != nil {
            guard let identity = expected.episodeIdentity, stream.matchesJellyfinHLSPrimarySubRip(expected),
                  JellyfinEpisodeStepStartup.exactHLSPrimarySubRip(
                    identity, in: stream.externalSubtitles, provider: stream.information?.subtitles ?? []
                  ) == expected else { return nil }
        }
        let client = PlaybackSubtitleClient(baseURL: server.baseURL, authorization: request.authorization,
                                           itemID: request.itemID, mediaSourceID: resolvedSource)
        return try? await client.loadExactText(trackID: expected.id)
    }

    private func loadJellyfinHLSEpisodeStepPGS(_ expected: PlaybackInformation.Track, from stream: PlaybackServer.Stream)
        async -> PGSSubtitleTimeline? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard let server, let verified = request.trackSelection?.jellyfinEpisodeStepHLS,
              server.matchesJellyfinHLSEpisodeStep(verified, in: stream),
              authorizedSecondaryChoiceScope(for: stream) != nil,
              let identity = JellyfinEpisodeStepStartup.embeddedPGSIdentity(expected),
              let offered = JellyfinEpisodeStepStartup.exactHLSPrimaryPGS(identity, in: stream.information?.subtitles ?? []),
              offered.id == expected.id, offered.language == expected.language,
              offered.title == expected.title, offered.displayTitle == expected.displayTitle,
              offered.isForced == expected.isForced, stream.jellyfinEmbeddedPGSTrack(offered.id) == offered,
              let client = jellyfinPGSClient(for: stream) else { return nil }
        return try? await client.loadPGS(trackID: offered.id)
    }
    #endif

    private func plexEpisodeEmbeddedSelection(_ selection: PlaybackEpisodeTrackSelection.Subtitle?,
                                               stream: PlaybackServer.Stream, asset: AVAsset) async
        -> (match: NativeMediaTracks.EpisodeTrackMatch, carriesChoice: Bool)? {
        guard case let .plexEmbedded(identity) = selection, let part = plexEpisodeSubtitlePart(in: stream) else { return nil }
        if let chosen = PlexSubtitleStream.matchingEpisodeEmbedded(identity, in: part),
           let match = await NativeMediaTracks.matchingEpisodeTrack(chosen, kind: .legible, in: asset) {
            return (match, true)
        }
        guard let confirmedPart = request.requiredPlexNextUpFile?.part,
              confirmedPart.partID == part.id, confirmedPart.key == part.key else { return nil }
        let saved = part.subtitles.filter(\.selected)
        guard saved.count == 1, let id = saved.first?.serverID,
              let full = PlexSubtitleStream.preplayEmbeddedChoice(id: id, partKey: part.key, streams: part.subtitles)?.embeddedIdentity,
              !full.isForced, let match = await NativeMediaTracks.matchingEpisodeTrack(full, kind: .legible, in: asset) else { return nil }
        // AVKit can otherwise activate its synthesized forced option for the saved language.
        return (match, false)
    }

    private func applyExplicitPlexEmbeddedSelection(_ select: () -> Bool) -> Bool {
        let alreadyExplicit = automaticMediaSelectionBeforeExplicitPlexSelection != nil
        // AVKit can reapply its automatic legible choice as playback starts.
        useExplicitPlexMediaSelection()
        if select() { return true }
        if !alreadyExplicit { restoreAutomaticPlexMediaSelection() }
        return false
    }

    private func restoreAutomaticPlexMediaSelection() {
        guard let previous = automaticMediaSelectionBeforeExplicitPlexSelection else { return }
        player.appliesMediaSelectionCriteriaAutomatically = previous
        automaticMediaSelectionBeforeExplicitPlexSelection = nil
    }

    private func useExplicitPlexMediaSelection() {
        guard automaticMediaSelectionBeforeExplicitPlexSelection == nil else { return }
        automaticMediaSelectionBeforeExplicitPlexSelection = player.appliesMediaSelectionCriteriaAutomatically
        player.appliesMediaSelectionCriteriaAutomatically = false
    }

    private enum PreparedSeriesPrimarySubtitle {
        case off(PreparedNativeSubtitleOff)
        case external(Int)
        case embedded(NativeMediaTracks.EpisodeTrackMatch)

        init?(_ selection: JellyfinSeriesPrimarySubtitleChoices.Startup.Selection?, asset: AVAsset,
              requiresUniqueLanguage: Bool = false) async {
            switch selection {
            case .off:
                guard let off = await PreparedNativeSubtitleOff(asset: asset) else { return nil }
                self = .off(off)
            case .external(let id):
                self = .external(id)
            case .embedded(let identity):
                guard let track = await NativeMediaTracks.matchingEpisodeTrack(identity, kind: .legible, in: asset,
                                                                             requiresUniqueLanguage: requiresUniqueLanguage)
                else { return nil }
                self = .embedded(track)
            case nil:
                return nil
            }
        }
    }

    private enum PreparedNativeSubtitleOff {
        case externalOnly
        case legible(AVMediaSelectionGroup)

        init?(asset: AVAsset) async {
            do {
                if let group = try await asset.loadMediaSelectionGroup(for: .legible) {
                    guard group.allowsEmptySelection else { return nil }
                    self = .legible(group)
                } else {
                    self = .externalOnly
                }
            } catch {
                return nil
            }
        }

        func apply(to item: AVPlayerItem) -> Bool {
            if case let .legible(group) = self {
                item.select(nil, in: group)
                return item.currentMediaSelection.selectedMediaOption(in: group) == nil
            }
            return true
        }
    }

    private typealias PlexAudioSelection = (group: AVMediaSelectionGroup, option: AVMediaSelectionOption)

    private typealias PlexSubtitleSelection = (group: AVMediaSelectionGroup, option: AVMediaSelectionOption?)

    private func preferredPlexSubtitle(for stream: PlaybackServer.Stream, in asset: AVAsset) async throws -> PlexSubtitleSelection? {
        guard stream.usesPlexPreplaySubtitle else { return nil }
        let group = try await asset.loadMediaSelectionGroup(for: .legible)
        if let requested = stream.preferredPlexEmbeddedSubtitle {
            guard let identity = requested.embeddedIdentity, let group,
                  let option = preferredPlexEmbeddedSubtitle(identity, in: group) else {
                throw PlaybackFailure(Self.unavailablePlexEmbeddedSubtitle)
            }
            return (group, option)
        }
        guard let group else { return nil }
        guard group.allowsEmptySelection else {
            throw PlaybackFailure(String(localized: "This Plex stream can’t turn off native subtitles."))
        }
        return (group, nil)
    }

    private func preparePlexEmbeddedSubtitle(_ subtitle: PlexSubtitleSelection?, in item: AVPlayerItem) {
        guard let subtitle, let option = subtitle.option else { return }
        useExplicitPlexMediaSelection()
        item.select(option, in: subtitle.group)
    }

    private func applyPlexPreplayTracks(audio: PlexAudioSelection?, subtitle: PlexSubtitleSelection?, in item: AVPlayerItem) throws {
        if audio != nil || subtitle != nil { useExplicitPlexMediaSelection() }
        if let subtitle {
            item.select(subtitle.option, in: subtitle.group)
            guard item.currentMediaSelection.selectedMediaOption(in: subtitle.group) == subtitle.option else {
                throw PlaybackFailure(Self.unavailablePlexEmbeddedSubtitle)
            }
        }
        if let audio {
            item.select(audio.option, in: audio.group)
            guard item.currentMediaSelection.selectedMediaOption(in: audio.group) == audio.option else {
                throw PlaybackFailure(Self.unavailablePlexAudio)
            }
        }
        mediaTracks.synchronizeSelection(for: item)
    }

    private static let unavailablePlexAudio = "The native player couldn’t match the selected Plex audio. Select Automatic audio and try again."

    private func preferredPlexAudio(_ choice: PlexPreplayAudio.Choice?, in asset: AVAsset) async throws
        -> PlexAudioSelection? {
        guard let choice else { return nil }
        guard let group = try? await asset.loadMediaSelectionGroup(for: .audible) else {
            throw PlaybackFailure(Self.unavailablePlexAudio)
        }
        let matches = group.options.filter { option in
            guard option.isPlayable else { return false }
            let identity = PlaybackEpisodeTrackIdentity(language: option.extendedLanguageTag ?? option.locale?.identifier, title: nil)
            return identity?.language == choice.language
        }
        guard matches.count == 1, let option = matches.first else {
            throw PlaybackFailure(Self.unavailablePlexAudio)
        }
        return (group, option)
    }

    private static let unavailablePlexEmbeddedSubtitle = String(localized: "The native player couldn’t match the selected Plex embedded caption. Select Automatic subtitles and try again.")

    private func preferredPlexEmbeddedSubtitle(_ identity: PlaybackEpisodeTrackIdentity, in group: AVMediaSelectionGroup)
        -> AVMediaSelectionOption? {
        let matches = group.options.filter { option in
            guard option.isPlayable else { return false }
            let forced = option.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
                || PlaybackEpisodeTrackIdentity.namesForcedSubtitles(option.displayName)
            let local = PlaybackEpisodeTrackIdentity(language: option.extendedLanguageTag ?? option.locale?.identifier, title: nil)
            return local?.language == identity.language && forced == identity.isForced
        }
        return matches.count == 1 ? matches.first : nil
    }

    private var currentTime: Double {
        #if MOONFIN_AETHER_COMPATIBILITY
        if let playback = compatibilityPlayback { return max(0, playback.position) }
        if compatibilityAttempted, player.currentItem == nil, let fallbackPosition { return fallbackPosition }
        #endif
        let time = player.currentTime().seconds
        return time.isFinite ? max(0, time) : 0
    }

    private var currentMediaTime: Double {
        #if MOONFIN_AETHER_COMPATIBILITY
        if let playback = compatibilityPlayback { return playback.position }
        #endif
        let position = currentTime + timeline.offset
        return min(position, timeline.duration ?? position)
    }

    private func itemEnded(_ item: AVPlayerItem) {
        guard player.currentItem === item, !isFinished else { return }
        if handleLiveFailure(in: item) { return }
        if let stream, let parts = stream.plexMedia?.parts, parts.indices.contains(stream.partIndex + 1) {
            guard !seeking else { return }
            let next = stream.partIndex + 1
            let position = parts[next].offset
            let attempt = generation
            seeking = true
            partTransitionTask = Task {
                guard generation == attempt, !Task.isCancelled else { return }
                await changePart(to: next, at: position, autoplay: true)
            }
        } else {
            finish(at: timeline.duration ?? currentMediaTime, naturalPlaybackEnd: true)
        }
    }

    private func changePart(to index: Int, at position: Double, autoplay: Bool) async {
        guard let server, let previous = stream else { return }
        let attempt = generation
        let rate = player.rate > 0 ? player.rate : player.defaultRate
        seeking = true
        isLoading = true
        removeItemObservers()
        player.pause()
        do {
            let replacement = try await server.resolvePart(index, of: previous)
            guard generation == attempt, !Task.isCancelled else {
                release(stream: replacement, from: server)
                return
            }

            let item: PreparedItem
            let audio: PlexAudioSelection?
            let subtitle: PlexSubtitleSelection?
            let directSplitSubtitleOff: PreparedNativeSubtitleOff?
            do {
                item = try await prepareItem(for: replacement)
                audio = try await preferredPlexAudio(replacement.preferredPlexAudio, in: item.playerItem.asset)
                subtitle = try await preferredPlexSubtitle(for: replacement, in: item.playerItem.asset)
                directSplitSubtitleOff = keepsDirectSplitPrimarySubtitlesOff && permitsDirectSplitSubtitleOff(for: replacement)
                    ? await PreparedNativeSubtitleOff(asset: item.playerItem.asset) : nil
            } catch {
                release(stream: replacement, from: server)
                throw error
            }
            guard generation == attempt, !Task.isCancelled else {
                release(stream: replacement, from: server)
                return
            }
            await installPlexReplacement(replacement, replacing: previous, from: server,
                                        prepared: item, position: position,
                                        autoplay: autoplay, rate: rate, attempt: attempt, preplayAudio: audio,
                                        preplaySubtitle: subtitle, directSplitSubtitleOff: directSplitSubtitleOff)
        } catch {
            guard generation == attempt, !Task.isCancelled else { return }
            seeking = false
            if hasExplicitMultipartPlexTracks {
                fallbackPosition = position
                isLoading = false
                prompt = .playback(error.localizedDescription, canTranscode: false)
            } else {
                playbackFailed(at: position)
            }
        }
    }

    private func installPlexReplacement(_ replacement: PlaybackServer.Stream, replacing previous: PlaybackServer.Stream,
                                        from server: PlaybackServer, prepared: PreparedItem, position: Double,
                                        autoplay: Bool, rate: Float, attempt: Int,
                                        preplayAudio: PlexAudioSelection? = nil, preplaySubtitle: PlexSubtitleSelection? = nil,
                                        cappedSubtitleOff: PreparedNativeSubtitleOff? = nil,
                                        directSplitSubtitleOff: PreparedNativeSubtitleOff? = nil) async {
        let item = prepared.playerItem
        let previousPrimary = externalSubtitleTracks.first { $0.id == selectedExternalSubtitle }
        let previousSecondary = externalSubtitleTracks.first { $0.id == selectedSecondaryExternalSubtitle }
        let followsPlexDefault = keepsDirectSplitPrimarySubtitlesOff || selectedExternalSubtitle == previous.preferredExternalSubtitle
        let previousCappedSubtitle = cappedPlexEpisodeSubtitle
        selectExternalSubtitle(nil)
        selectSecondaryExternalSubtitle(nil)
        release(stream: previous, from: server)
        stream = replacement
        timeline = PlaybackTimeline(policy: timeline.policy, offset: replacement.partOffset, duration: replacement.runtime)
        lastObservedPlaybackTime = nil
        replaceNativeItem(with: prepared)
        preparePlexEmbeddedSubtitle(preplaySubtitle, in: item)
        externalSubtitleTracks = replacement.externalSubtitles
        updateBurnedSubtitleControls(for: replacement)
        if keepsDirectSplitPrimarySubtitlesOff {
            keepsDirectSplitPrimarySubtitlesOff = directSplitSubtitleOff.map { off in
                applyExplicitPlexEmbeddedSelection { off.apply(to: item) }
            } ?? false
        }
        recordedCappedPlexSubtitle = nil
        if previousCappedSubtitle == .off, let cappedSubtitleOff,
           applyExplicitPlexEmbeddedSelection({ cappedSubtitleOff.apply(to: item) }) {
            recordedCappedPlexSubtitle = .off
        } else if case let .plexEmbedded(identity) = previousCappedSubtitle,
                  replacement.verifiedCappedPlexEmbeddedSubtitle == identity {
            recordedCappedPlexSubtitle = .plexEmbedded(identity)
        }
        if replacement.usesPlexPreplaySubtitle {
            selectExternalSubtitle(replacement.preferredExternalSubtitle)
        } else {
            if !keepsDirectSplitPrimarySubtitlesOff {
                if case let .track(identity) = previousCappedSubtitle, permitsCappedPlexSubtitleSelection(for: replacement) {
                    let choice = PlexSubtitleStream.matchingEpisodeSRT(identity, in: replacement.plexPart?.subtitles ?? [])
                    if let choice, externalSubtitleTracks.contains(choice) {
                        selectExternalSubtitle(choice.id, mode: .plexEpisode(fallback: replacement.preferredExternalSubtitle))
                    } else {
                        selectExternalSubtitle(replacement.preferredExternalSubtitle)
                    }
                } else if followsPlexDefault {
                    selectExternalSubtitle(replacement.preferredExternalSubtitle)
                } else if let previousPrimary {
                    selectExternalSubtitle(matchingPlexSubtitle(previousPrimary)?.id)
                }
            }
            if let previousSecondary {
                selectSecondaryExternalSubtitle(matchingPlexSubtitle(previousSecondary)?.id)
            }
        }
        loadPlaybackInformation(from: item, stream: replacement, attempt: attempt)
        observe(item: item)

        let target = timeline.resolve(mediaTime: position)
        let hasPreplayTracks = replacement.usesPlexPreplaySubtitle || preplayAudio != nil
        if target.playerTime > 0 || hasPreplayTracks {
            await seek(to: target, autoplay: autoplay && !hasPreplayTracks)
            guard generation == attempt, !Task.isCancelled, player.currentItem === item else { return }
        } else {
            setEditMute(target.isMuted)
            seeking = false
            updateMarker(at: target.mediaTime)
            if autoplay { player.playImmediately(atRate: rate) }
            if canReportPosition { reportPosition(currentMediaTime) }
            if startedReporting { reportProgress() }
        }
        if hasPreplayTracks, prompt == nil {
            do { try applyPlexPreplayTracks(audio: preplayAudio, subtitle: preplaySubtitle, in: item) }
            catch {
                fallbackPosition = position
                isLoading = false
                prompt = .playback(error.localizedDescription, canTranscode: false)
                return
            }
            if autoplay { player.playImmediately(atRate: rate) }
        }
        isLoading = false
    }

    private func updateBurnedSubtitleControls(for stream: PlaybackServer.Stream) {
        if request.serverKind == .jellyfin {
            #if os(iOS)
            let offersSelection = UIDevice.current.userInterfaceIdiom == .phone && !startsPaused
            burnedSubtitleTracks = offersSelection ? stream.jellyfinBitmapTracks : []
            selectedBurnedSubtitleID = offersSelection ? stream.selectedBurnedSubtitleID : nil
            #endif
            return
        }
        burnedSubtitleTracks = startsPaused || request.isAudio ? [] : stream.burnedSubtitleTracks
        selectedBurnedSubtitleID = stream.selectedBurnedSubtitleID
    }

    func switchCappedPlexAudio(_ id: Int) async {
        guard !isSwitchingCappedPlexAudio, !isSwitchingBurnedSubtitle, !seeking, id != selectedCappedPlexAudio,
              let choice = cappedPlexAudioChoices.first(where: { $0.id == id }),
              let previous = stream, let server, let previousItem = player.currentItem else { return }
        let attempt = generation
        isSwitchingCappedPlexAudio = true
        audioTrackError = nil
        defer { if generation == attempt { isSwitchingCappedPlexAudio = false } }
        do {
            let replacement = try await server.replacingCappedPlexAudio(choice, in: previous)
            let prepared: PreparedItem
            let cappedSubtitleOff: PreparedNativeSubtitleOff?
            do {
                prepared = try await prepareItem(for: replacement)
                guard try await prepared.playerItem.asset.load(.isPlayable) else {
                    throw PlaybackFailure(String(localized: "Plex couldn’t verify the selected audio for this file."))
                }
                cappedSubtitleOff = permitsCappedPlexSubtitleSelection(for: replacement)
                    ? await PreparedNativeSubtitleOff(asset: prepared.playerItem.asset) : nil
                guard generation == attempt, player.currentItem === previousItem, !isFinished, !Task.isCancelled else {
                    throw CancellationError()
                }
                guard !seeking else {
                    throw PlaybackFailure(String(localized: "Wait for the current seek to finish before changing audio."))
                }
            } catch {
                await server.release(replacement)
                throw error
            }

            let position = currentMediaTime
            let autoplay = player.timeControlStatus != .paused
            let rate = player.rate > 0 ? player.rate : player.defaultRate
            seeking = true
            isLoading = true
            removeItemObservers()
            player.pause()
            await installPlexReplacement(replacement, replacing: previous, from: server, prepared: prepared,
                                        position: position, autoplay: autoplay, rate: rate, attempt: attempt,
                                        cappedSubtitleOff: cappedSubtitleOff)
            if generation == attempt, player.currentItem === prepared.playerItem, prompt == nil, !isFinished {
                recordedCappedPlexAudio = PlaybackEpisodeTrackIdentity(language: choice.language, title: choice.title)
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == attempt, player.currentItem === previousItem, !isFinished else { return }
            audioTrackError = (error as? PlaybackFailure)?.message ?? String(localized: "Plex couldn’t verify the selected audio for this file.")
        }
    }

    func switchBurnedSubtitle(_ id: Int?) async throws {
        guard !isSwitchingBurnedSubtitle, !isSwitchingCappedPlexAudio, !isChangingStreamingQuality, !isLoading,
              !isFinished, !startsPaused, prompt == nil, let previous = stream, let server,
              let previousItem = player.currentItem, !burnedSubtitleTracks.isEmpty, id != selectedBurnedSubtitleID else { return }
        if request.serverKind == .jellyfin {
            try await switchJellyfinBitmapSubtitle(id, replacing: previous, server: server, previousItem: previousItem)
            return
        }
        let attempt = generation
        isSwitchingBurnedSubtitle = true
        subtitleError = nil
        defer { if generation == attempt { isSwitchingBurnedSubtitle = false } }
        let replacement = try await server.replacingBurnedSubtitle(id, in: previous)
        let prepared: PreparedItem
        do {
            prepared = try await prepareItem(for: replacement)
            guard try await prepared.playerItem.asset.load(.isPlayable) else {
                throw PlaybackFailure("Plex could not open playback with the selected subtitle.")
            }
            guard generation == attempt, player.currentItem === previousItem, !isFinished, !Task.isCancelled else {
                throw CancellationError()
            }
            guard !seeking else { throw PlaybackFailure("Wait for the current seek to finish before changing subtitles.") }
        } catch {
            if generation == attempt, player.currentItem === previousItem {
                await server.discardBurnedSubtitleReplacement(replacement, restoring: previous)
            } else {
                release(stream: replacement, from: server)
            }
            throw error
        }

        let position = currentMediaTime
        let autoplay = player.timeControlStatus != .paused
        let rate = player.rate > 0 ? player.rate : player.defaultRate
        seeking = true
        isLoading = true
        removeItemObservers()
        player.pause()
        await installPlexReplacement(replacement, replacing: previous, from: server, prepared: prepared, position: position,
                                    autoplay: autoplay, rate: rate, attempt: attempt)
        if generation == attempt, player.currentItem === prepared.playerItem, prompt == nil, !isFinished,
           selectedBurnedSubtitleID == id, let identity = replacement.verifiedCappedPlexEmbeddedSubtitle {
            recordedCappedPlexSubtitle = .plexEmbedded(identity)
        }
    }

    private func switchJellyfinBitmapSubtitle(_ id: Int?, replacing previous: PlaybackServer.Stream,
                                             server: PlaybackServer, previousItem: AVPlayerItem) async throws {
        guard startedReporting, !seeking else { throw PlaybackFailure("Wait for playback to settle before changing subtitles.") }
        let attempt = generation
        isSwitchingBurnedSubtitle = true
        subtitleError = nil
        defer { if generation == attempt { isSwitchingBurnedSubtitle = false } }

        let replacement = try await server.replacingJellyfinBitmapSubtitle(
            id, in: previous, position: currentMediaTime, quality: streamingQuality
        )
        let prepared: PreparedItem
        do {
            prepared = try await prepareItem(for: replacement)
            guard try await prepared.playerItem.asset.load(.isPlayable) else {
                throw PlaybackFailure("Jellyfin could not open playback with the selected subtitle.")
            }
            guard generation == attempt, player.currentItem === previousItem, !isFinished, !Task.isCancelled else {
                throw CancellationError()
            }
            guard startedReporting, !seeking else {
                throw PlaybackFailure("Wait for playback to settle before changing subtitles.")
            }
        } catch {
            await server.release(replacement)
            throw error
        }

        let position = currentMediaTime
        let autoplay = !isPaused
        let rate = player.rate > 0 ? player.rate : player.defaultRate
        let policy = timeline.policy
        isLoading = true
        seeking = true
        player.pause()
        reportProgress(.stop, at: position, requiresAcceptedJellyfinStop: true)
        startedReporting = false
        let accepted = await reportTask?.value == true
        guard generation == attempt, player.currentItem === previousItem, !isFinished else {
            await server.release(replacement)
            return
        }
        guard accepted else {
            startedReporting = true
            seeking = false
            isLoading = false
            if autoplay { player.playImmediately(atRate: rate) }
            await server.release(replacement)
            throw PlaybackFailure("Jellyfin did not confirm the previous playback session ended.")
        }

        removeItemObservers()
        selectExternalSubtitle(nil)
        selectSecondaryExternalSubtitle(nil)
        canReportPosition = false
        stream = replacement
        lastObservedPlaybackTime = nil
        await install(stream: replacement, policy: policy, initialTime: position, attempt: attempt,
                      preparedItem: prepared, autoplay: autoplay)
    }

    #if os(iOS) || os(tvOS)
    var jellyfinHLSAudioMenu: JellyfinHLSAudioMenu? {
        guard !startsPaused, !isLoading, !isFinished, !seeking, prompt == nil, startedReporting,
              !isChangingStreamingQuality, !isSwitchingBurnedSubtitle,
              player.currentItem?.status == .readyToPlay, mediaTracks.hasLoadedTracks, audioTracks.count <= 1,
              selectedEmbeddedSubtitle == nil,
              selectedSecondaryExternalSubtitle == nil || activeJellyfinHLSSecondarySubtitle != nil,
              selectedBurnedSubtitleID == nil, let server, let stream,
              selectedExternalSubtitle == nil || activeJellyfinHLSAudioSubtitle(in: stream) != nil else { return nil }
        return server.jellyfinHLSAudio(in: stream)
    }

    private var activeJellyfinHLSSecondarySubtitle: PlaybackSubtitleTrack? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard request.isEpisode, request.trackSelection?.subtitles == .off, selectedExternalSubtitle == nil else { return nil }
        return loadedJellyfinHLSSecondarySubRip
    }

    private var loadedJellyfinHLSSecondarySubRip: PlaybackSubtitleTrack? {
        guard let stream, let id = selectedSecondaryExternalSubtitle, id != selectedExternalSubtitle,
              secondarySubtitleCues != nil, secondarySubtitleScope != nil else { return nil }
        let matches = stream.verifiedJellyfinHLSSecondarySubRip.filter { $0.id == id }
        return matches.count == 1 ? matches.first : nil
    }

    private var activeJellyfinHLSQualitySubtitle: PlaybackServer.JellyfinHLSQualitySubtitle? {
        guard selectedEmbeddedSubtitle == nil, selectedBurnedSubtitleID == nil else { return nil }
        if let secondary = activeJellyfinHLSSecondarySubtitle {
            return .secondarySubRip(secondary)
        }
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        if let track = verifiedJellyfinHLSPrimarySubRip, selectedExternalSubtitle == track.id,
           subtitleCues != nil, bitmapSubtitleCues == nil, jellyfinHLSPrimarySubRipScope(for: track) != nil {
            let secondary = loadedJellyfinHLSSecondarySubRip
            guard selectedSecondaryExternalSubtitle == nil || secondary != nil else { return nil }
            return .primarySubRip(track, secondary: secondary)
        }
        if request.isEpisode, request.episodeContext != nil,
           request.trackSelection?.subtitles == .off, selectedSecondaryExternalSubtitle == nil,
           let stream, stream.sourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame,
           server?.jellyfinCleanHLSAudioTrack(in: stream) != nil, authorizedSecondaryChoiceScope(for: stream) != nil,
           case .embeddedPGS(let track) = activeJellyfinHLSAudioSubtitle(in: stream) {
            return .primaryEmbeddedPGS(track)
        }
        return nil
    }

    private enum JellyfinHLSAudioSubtitle: Equatable {
        case externalSubRip(PlaybackSubtitleTrack)
        case embeddedPGS(PlaybackInformation.Track)

        var id: Int {
            switch self {
            case .externalSubRip(let track): track.id
            case .embeddedPGS(let track): track.id
            }
        }

        func matches(_ stream: PlaybackServer.Stream) -> Bool {
            switch self {
            case .externalSubRip(let track):
                return stream.externalSubtitles.contains(track)
            case .embeddedPGS(let track):
                return stream.jellyfinEmbeddedPGSTrack(track.id) == track
            }
        }
    }

    private func activeJellyfinHLSAudioSubtitle(in stream: PlaybackServer.Stream) -> JellyfinHLSAudioSubtitle? {
        guard request.isMovie || request.isEpisode, let id = selectedExternalSubtitle else { return nil }
        if subtitleCues != nil, bitmapSubtitleCues == nil,
           let track = stream.externalSubtitles.first(where: { $0.id == id && $0.isJellyfinExternalSubRip }) {
            return .externalSubRip(track)
        }
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        if subtitleCues == nil, bitmapSubtitleCues != nil, jellyfinPGSClient(for: stream) != nil,
           let track = stream.jellyfinEmbeddedPGSTrack(id) {
            return .embeddedPGS(track)
        }
        return nil
    }

    func selectJellyfinHLSAudio(_ id: Int, on item: AVPlayerItem) async {
        guard player.currentItem === item, let choices = jellyfinHLSAudioMenu, id != choices.selected,
              choices.tracks.contains(where: { $0.id == id }), let previous = stream, let server else { return }
        let attempt = generation
        let subtitle = activeJellyfinHLSAudioSubtitle(in: previous)
        let secondary = activeJellyfinHLSSecondarySubtitle
        isLoading = true
        audioTrackError = nil
        defer { if generation == attempt { isLoading = false } }
        do {
            let replacement = try await server.replacingJellyfinHLSAudio(id, in: previous, position: currentMediaTime,
                                                                             quality: qualityOverride,
                                                                             forceTranscoding: forceTranscoding)
            do {
                if let subtitle, !subtitle.matches(replacement) {
                    throw PlaybackFailure(String(localized: "The selected subtitle is unavailable."))
                }
                if let secondary,
                   replacement.verifiedJellyfinHLSSecondarySubRip.filter({ $0.id == secondary.id }) != [secondary] {
                    throw PlaybackFailure(String(localized: "The selected subtitle is unavailable."))
                }
                var prepared = try await prepareItem(for: replacement)
                guard try await prepared.playerItem.asset.load(.isPlayable),
                      let off = await PreparedNativeSubtitleOff(asset: prepared.playerItem.asset),
                      off.apply(to: prepared.playerItem) else {
                    throw PlaybackFailure(String(localized: "Jellyfin could not open playback with the selected audio track."))
                }
                prepared.jellyfinHLSReplacementSubtitleOff = off
                guard generation == attempt, player.currentItem === item, !isFinished, !Task.isCancelled,
                      startedReporting, !seeking, prompt == nil,
                      selectedEmbeddedSubtitle == nil, selectedExternalSubtitle == subtitle?.id,
                      activeJellyfinHLSAudioSubtitle(in: previous) == subtitle,
                      selectedSecondaryExternalSubtitle == secondary?.id,
                      activeJellyfinHLSSecondarySubtitle == secondary, selectedBurnedSubtitleID == nil else {
                    throw CancellationError()
                }
                try await adoptJellyfinHLSRendition(replacement, replacing: previous, using: server, prepared: prepared,
                                                     item: item, attempt: attempt, retainsSubtitle: subtitle != nil || secondary != nil)
                #if os(iOS) || os(tvOS)
                let canCarryAudio = switch subtitle {
                case nil, .embeddedPGS: true
                case .externalSubRip: offersJellyfinHLSExternalSubRipHandoff
                }
                if secondary == nil, request.isEpisode, canCarryAudio, generation == attempt, player.currentItem === prepared.playerItem,
                   let session = replacement.sessionID,
                   let track = replacement.information?.audio.first(where: { $0.id == id }),
                   let identity = JellyfinSeriesAudioChoices.identity(of: track) {
                    chosenJellyfinHLSAudio = (session, identity, subtitle == nil)
                }
                #endif
            } catch {
                await server.release(replacement)
                throw error
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == attempt, player.currentItem === item, !isFinished else { return }
            audioTrackError = (error as? PlaybackFailure)?.message ?? String(localized: "Jellyfin could not open playback with the selected audio track.")
        }
    }

    private func adoptJellyfinHLSRendition(_ replacement: PlaybackServer.Stream, replacing previous: PlaybackServer.Stream,
                                         using server: PlaybackServer, prepared: PreparedItem,
                                         item: AVPlayerItem, attempt: Int, retainsSubtitle: Bool,
                                         quality: StreamingQuality? = nil, reconnectAutoplay: Bool? = nil) async throws {
        let position = currentMediaTime
        let policy = timeline.policy
        let autoplay = reconnectAutoplay ?? !isPaused
        let rate = player.rate > 0 ? player.rate : player.defaultRate
        if retainsSubtitle {
            updateSubtitleText()
            holdsJellyfinHLSReplacementSubtitle = true
        }
        defer {
            if retainsSubtitle, generation == attempt {
                holdsJellyfinHLSReplacementSubtitle = false
                updateSubtitleText()
            }
        }
        seeking = true
        player.pause()
        reportProgress(.stop, at: position, requiresAcceptedJellyfinStop: true, releaseAfterStop: false)
        startedReporting = false
        // The handoff owns the old encoder while Stop is in flight, including if the viewer closes.
        stream = nil
        let stopped = await reportTask?.value == true
        guard stopped else {
            if generation == attempt, player.currentItem === item, !isFinished {
                stream = previous
                startedReporting = true
                seeking = false
                if autoplay, reconnectAutoplay == nil { player.playImmediately(atRate: rate) }
                throw PlaybackFailure("Jellyfin did not confirm the previous playback session ended.")
            }
            await server.release(previous)
            throw CancellationError()
        }

        let cleanup = Task { await server.release(previous, requiresAcceptedEncoderRelease: true) }
        if generation == attempt { reportTask = cleanup }
        let released = await cleanup.value
        guard generation == attempt, player.currentItem === item, !isFinished else { throw CancellationError() }
        guard released else {
            stop()
            isLoading = false
            fallbackPosition = position
            prompt = .playback(String(localized: "Jellyfin couldn’t confirm that the previous encoder closed."), canTranscode: false)
            throw CancellationError()
        }
        guard !Task.isCancelled else {
            stop()
            isLoading = false
            throw CancellationError()
        }

        removeItemObservers()
        if retainsSubtitle { nativeSubtitleSelection = nil }
        canReportPosition = false
        stream = replacement
        if let quality {
            streamingQuality = quality
            qualityOverride = quality
            forceTranscoding = quality != .automatic
        }
        lastObservedPlaybackTime = nil
        await install(stream: replacement, policy: policy, initialTime: position, attempt: attempt,
                      preparedItem: prepared, autoplay: autoplay)
    }
    #endif

    func changeStreamingQuality(_ choice: StreamingQuality) async throws {
        guard offersStreamingQuality, !isChangingStreamingQuality, !isSwitchingBurnedSubtitle, choice != streamingQuality,
              let previous = stream, let server, let previousItem = player.currentItem else { return }
        if request.isLive {
            try await changeLiveStreamingQuality(choice, previous: previous, server: server)
            return
        }
        let attempt = generation
        isChangingStreamingQuality = true
        streamingQualityError = nil
        defer { if generation == attempt { isChangingStreamingQuality = false } }

        #if os(iOS) || os(tvOS)
        if let subtitle = activeJellyfinHLSQualitySubtitle {
            try await changeJellyfinHLSQuality(choice, retaining: subtitle, previous: previous,
                                               previousItem: previousItem, server: server, attempt: attempt)
            return
        }
        #endif
        let replacement = try await server.resolveQuality(choice, replacing: previous, position: currentMediaTime)
        let prepared: PreparedItem
        do {
            prepared = try await prepareItem(for: replacement)
            guard try await prepared.playerItem.asset.load(.isPlayable) else {
                throw PlaybackFailure("The server could not open playback at the selected bitrate.")
            }
            guard generation == attempt, player.currentItem === previousItem, !isFinished, !Task.isCancelled else {
                throw CancellationError()
            }
            guard !seeking else { throw PlaybackFailure("Wait for the current seek to finish before changing quality.") }
        } catch {
            release(stream: replacement, from: server)
            throw error
        }

        let position = currentMediaTime
        let policy = timeline.policy
        let autoplay = player.timeControlStatus != .paused
        let primary = selectedExternalSubtitle
        let secondary = selectedSecondaryExternalSubtitle
        let awaitsJellyfinStop = request.serverKind == .jellyfin && startedReporting
        isLoading = true
        if awaitsJellyfinStop {
            let rate = player.rate > 0 ? player.rate : player.defaultRate
            seeking = true
            player.pause()
            reportProgress(.stop, at: position, requiresAcceptedJellyfinStop: true)
            startedReporting = false
            let accepted = await reportTask?.value == true
            guard generation == attempt, player.currentItem === previousItem, !isFinished else {
                await server.release(replacement)
                return
            }
            seeking = false
            guard accepted else {
                startedReporting = true
                isLoading = false
                if autoplay { player.playImmediately(atRate: rate) }
                await server.release(replacement)
                throw PlaybackFailure("Jellyfin did not confirm the previous playback session ended.")
            }
        }

        removeItemObservers()
        selectExternalSubtitle(nil)
        selectSecondaryExternalSubtitle(nil)
        player.pause()
        if !awaitsJellyfinStop {
            if startedReporting { reportProgress(.stop, at: position) }
            else { release(stream: previous, from: server) }
        }
        startedReporting = false
        canReportPosition = false
        stream = replacement
        lastObservedPlaybackTime = nil
        streamingQuality = choice
        qualityOverride = choice
        forceTranscoding = choice != .automatic
        await install(stream: replacement, policy: policy, initialTime: position, attempt: attempt,
                      preparedItem: prepared, autoplay: autoplay)
        guard generation == attempt, player.currentItem === prepared.playerItem, prompt == nil else { return }
        if let primary, externalSubtitleTracks.contains(where: { $0.id == primary }) { selectExternalSubtitle(primary) }
        if let secondary, secondarySubtitleTracks.contains(where: { $0.id == secondary }) { selectSecondaryExternalSubtitle(secondary) }
    }

    #if os(iOS) || os(tvOS)
    private func changeJellyfinHLSQuality(_ choice: StreamingQuality, retaining subtitle: PlaybackServer.JellyfinHLSQualitySubtitle,
                                         previous: PlaybackServer.Stream, previousItem: AVPlayerItem,
                                          server: PlaybackServer, attempt: Int) async throws {
        guard startedReporting, !seeking else {
            throw PlaybackFailure("Wait for the current seek to finish before changing quality.")
        }
        let replacement = try await server.replacingJellyfinHLSQuality(choice, in: previous, retaining: subtitle,
                                                                      position: currentMediaTime)
        do {
            var prepared = try await prepareItem(for: replacement)
            guard try await prepared.playerItem.asset.load(.isPlayable),
                  let off = await PreparedNativeSubtitleOff(asset: prepared.playerItem.asset),
                  off.apply(to: prepared.playerItem) else {
                throw PlaybackFailure("The server could not open playback at the selected bitrate.")
            }
            guard generation == attempt, player.currentItem === previousItem, !isFinished, !Task.isCancelled,
                  startedReporting, !seeking, prompt == nil, activeJellyfinHLSQualitySubtitle == subtitle else {
                throw CancellationError()
            }
            prepared.jellyfinHLSReplacementSubtitleOff = off
            isLoading = true
            defer { if generation == attempt { isLoading = false } }
            try await adoptJellyfinHLSRendition(replacement, replacing: previous, using: server, prepared: prepared,
                                               item: previousItem, attempt: attempt, retainsSubtitle: true, quality: choice)
        } catch {
            await server.release(replacement)
            throw error
        }
    }
    #endif

    private var stagesJellyfinLiveStreamingQuality: Bool {
        guard request.serverKind == .jellyfin else { return false }
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .phone
        #elseif os(tvOS)
        return true
        #else
        return false
        #endif
    }

    private func changeLiveStreamingQuality(_ choice: StreamingQuality, previous: PlaybackServer.Stream,
                                            server: PlaybackServer) async throws {
        let stagesReplacement = stagesJellyfinLiveStreamingQuality
        let originalAttempt = generation
        if stagesReplacement { isChangingStreamingQuality = true }
        defer {
            if stagesReplacement, generation == originalAttempt { isChangingStreamingQuality = false }
        }

        let staged: (stream: PlaybackServer.Stream, item: PreparedItem)? = stagesReplacement
            ? try await stageJellyfinLiveStreamingQuality(choice, previous: previous, server: server)
            : nil
        let autoplay = player.timeControlStatus != .paused
        if let staged {
            do {
                try await confirmJellyfinLiveQualityStop(previous, server: server)
            } catch {
                release(stream: staged.stream, from: server)
                throw error
            }
        } else {
            stop()
        }
        let attempt = generation
        isChangingStreamingQuality = true
        isLoading = true
        defer {
            if generation == attempt {
                isChangingStreamingQuality = false
                isLoading = false
            }
        }

        do {
            try await awaitLiveTunerRelease(at: attempt)
        } catch {
            if let staged { release(stream: staged.stream, from: server) }
            throw error
        }
        let replacement: PlaybackServer.Stream
        let prepared: PreparedItem
        if let staged {
            replacement = staged.stream
            prepared = staged.item
        } else {
            (replacement, prepared) = try await prepareLiveStreamingQuality(choice, previous: previous, server: server,
                                                                           attempt: attempt)
        }

        self.server = server
        stream = replacement
        streamingQuality = choice
        qualityOverride = choice
        forceTranscoding = choice != .automatic
        await install(stream: replacement, policy: nil, initialTime: 0, attempt: attempt,
                      preparedItem: prepared, autoplay: autoplay)
    }

    private func confirmJellyfinLiveQualityStop(_ original: PlaybackServer.Stream, server: PlaybackServer) async throws {
        guard canSwitchLiveChannel, !seeking, stream?.sessionID == original.sessionID,
              let item = player.currentItem, !Task.isCancelled else { throw CancellationError() }
        guard startedReporting else {
            stop()
            return
        }
        let attempt = generation
        let position = currentMediaTime
        let wasPlaying = !isPaused
        let rate = player.rate > 0 ? player.rate : player.defaultRate
        let canSeek = liveTVTimeShift != nil
        let muted = player.isMuted
        let volume = Int((player.volume * 100).rounded())
        let wantsLiveRecovery = liveRecovery.wantsPlayback
        seeking = true
        liveRecovery.wantsPlayback = false
        cancelLiveRecoveryWatch()
        player.pause()
        reportProgress(.stop, at: position, releaseAfterStop: false)
        startedReporting = false
        // This operation owns the original reference until the Stop settles, including during player dismissal.
        stream = nil
        let accepted = await reportTask?.value == true
        guard generation == attempt, player.currentItem === item, !isFinished else {
            if accepted {
                release(stream: original, from: server)
            } else {
                let pending = reportTask
                reportTask = Task {
                    _ = await pending?.value
                    return await server.report(.stop, stream: original, seconds: position, paused: true, muted: muted,
                                               volume: volume, canSeek: canSeek)
                }
            }
            throw CancellationError()
        }
        guard accepted else {
            stream = original
            seeking = false
            startedReporting = true
            liveRecovery.wantsPlayback = wantsLiveRecovery
            if wasPlaying { player.playImmediately(atRate: rate) }
            updateLivePlaybackIntent()
            throw PlaybackFailure("Jellyfin did not confirm the previous playback session ended.")
        }
        release(stream: original, from: server)
        stop()
    }

    private func stageJellyfinLiveStreamingQuality(_ choice: StreamingQuality, previous: PlaybackServer.Stream,
                                                  server: PlaybackServer) async throws -> (PlaybackServer.Stream, PreparedItem) {
        let attempt = generation
        let item = player.currentItem
        let (replacement, prepared) = try await prepareLiveStreamingQuality(choice, previous: previous, server: server,
                                                                             attempt: attempt, keepsOriginalOpen: true)
        guard player.currentItem === item, canSwitchLiveChannel, !seeking else {
            release(stream: replacement, from: server)
            throw CancellationError()
        }
        return (replacement, prepared)
    }

    private func prepareLiveStreamingQuality(_ choice: StreamingQuality, previous: PlaybackServer.Stream,
                                             server: PlaybackServer, attempt: Int,
                                             keepsOriginalOpen: Bool = false) async throws -> (PlaybackServer.Stream, PreparedItem) {
        let replacement = try await server.resolveLiveQuality(choice, replacing: previous, keepingOriginalOpen: keepsOriginalOpen)
        do {
            guard generation == attempt, !Task.isCancelled else { throw CancellationError() }
            if keepsOriginalOpen { try await server.verifyJellyfinLiveQualityPlaylist(replacement) }
            guard generation == attempt, !Task.isCancelled else { throw CancellationError() }
            let prepared = try await prepareItem(for: replacement)
            guard try await prepared.playerItem.asset.load(.isPlayable) else {
                throw PlaybackFailure("The server could not play the live channel at the selected bitrate.")
            }
            guard generation == attempt, !Task.isCancelled else { throw CancellationError() }
            return (replacement, prepared)
        } catch {
            release(stream: replacement, from: server)
            throw error
        }
    }

    private func matchingPlexSubtitle(_ track: PlaybackSubtitleTrack) -> PlaybackSubtitleTrack? {
        externalSubtitleTracks.first { $0.title == track.title && $0.plexSource?.format == track.plexSource?.format }
    }

    #if os(iOS) || os(tvOS)
    func activeJellyfinHLSInfoTracks(_ information: PlaybackInformation) -> (audio: Int?, subtitle: Int?) {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return (nil, nil) }
        #endif
        guard request.isMovie, !startsPaused, startedReporting, !isLoading, !isFinished, prompt == nil,
              !isChangingStreamingQuality, !isSwitchingBurnedSubtitle,
              let item = player.currentItem, item.status == .readyToPlay, mediaTracks.hasLoadedTracks,
              audioTracks.count <= 1, let server, let stream, let source = stream.sourceID,
              source.caseInsensitiveCompare(request.itemID) == .orderedSame,
              let audio = server.jellyfinCleanHLSAudioTrack(in: stream),
              information.negotiatedJellyfinAudio == audio else { return (nil, nil) }

        #if os(iOS)
        guard let target = iPhonePrimaryTextCaptionTarget, target.item == ObjectIdentifier(item),
              target.sourceID == source, target.track.isJellyfinExternalSubRip else { return (audio.id, nil) }
        let track = target.track
        #else
        guard selectedBurnedSubtitleID == nil, selectedEmbeddedSubtitle == nil,
              let origin = request.serverURL, PlaybackHTTP.sameOrigin(origin, server.baseURL),
              case let .externalSubRip(track) = activeJellyfinHLSAudioSubtitle(in: stream),
              stream.externalSubtitles.filter({ $0.id == track.id }) == [track],
              primarySubtitleTrack(track.id) == track else { return (audio.id, nil) }
        #endif
        let subtitles = information.subtitles.filter { $0.id == track.id }
        guard subtitles.count == 1, let subtitle = subtitles.first,
              subtitle.isExternal == true, subtitle.codec == "SubRip",
              stream.information?.subtitles.filter({ $0.id == subtitle.id }) == [subtitle]
        else { return (audio.id, nil) }
        return (audio.id, subtitle.id)
    }
    #endif

    private func loadPlaybackInformation(from item: AVPlayerItem, stream: PlaybackServer.Stream, attempt: Int) {
        playbackInformationTask?.cancel()
        let basic = stream.information ?? PlaybackInformation(method: stream.method, streamURL: stream.url, localURL: request.localURL)
        playbackInformation = basic
        guard !request.isLive else { return }
        playbackInformationTask = Task {
            let information = await basic.addingAssetTracks(item.asset, includeVideo: !request.isAudio,
                                                           observesJellyfinDelivery: request.serverKind == .jellyfin)
            guard generation == attempt, player.currentItem === item, !Task.isCancelled else { return }
            playbackInformation = information
        }
    }

    private func observe(item: AVPlayerItem, explicitlyStartsWithSubtitlesOff: Bool = false) {
        mediaTracks.load(for: item) { [weak self, weak item] in
            guard let self, let item, player.currentItem === item else { return }
            if explicitlyStartsWithSubtitlesOff || recordedCappedPlexSubtitle != nil || keepsDirectSplitPrimarySubtitlesOff {
                mediaTracks.keepEmbeddedSubtitlesOff(for: item)
            }
            applyEpisodeTracks(to: item)
        }
        periodicObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.timeChanged() }
        }
        if let policy = timeline.policy {
            let boundaries = Set(policy.boundaries.filter { $0 > 0 })
                .sorted().map { NSValue(time: Self.cmTime($0)) }
            if !boundaries.isEmpty {
                boundaryObserver = player.addBoundaryTimeObserver(forTimes: boundaries, queue: .main) { [weak self] in
                    MainActor.assumeIsolated { self?.timeChanged() }
                }
            }
        }
        let center = NotificationCenter.default
        let attempt = generation
        let rateChangeReasonKey = AVPlayer.rateDidChangeReasonKey
        notificationObservers = [
            center.addObserver(forName: AVPlayer.rateDidChangeNotification, object: player, queue: .main) { [weak self] notice in
                let reason = notice.userInfo?[rateChangeReasonKey] as? String
                MainActor.assumeIsolated {
                    guard let self, self.generation == attempt else { return }
                    guard reason == AVPlayer.RateDidChangeReason.setRateCalled.rawValue else {
                        self.unpauseRewindPosition = nil
                        return
                    }
                    self.updateLivePlaybackIntent()
                    guard !self.isLoading, !self.seeking, !self.isFinished,
                          self.prompt == nil, !self.hasTemporaryNavigationPause else { return }
                    #if os(iOS)
                    self.jellyfinHLSWantsPlayback = !self.isPaused
                    #endif
                    self.considerUnpauseRewind()
                    if self.player.rate == 0 { self.onActivity?() }
                }
            },
            center.addObserver(forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.mediaSelectionChanged(for: item) }
            },
            center.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let pause = self.unpauseRewindPosition,
                       abs(pause - self.currentMediaTime) >= Self.unpausePositionTolerance {
                        self.unpauseRewindPosition = nil
                    }
                    self.timeChanged(afterSeek: true)
                }
            },
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.itemEnded(item) }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] notice in
                let error = notice.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                MainActor.assumeIsolated {
                    guard let self, self.player.currentItem === item else { return }
                    self.handlePlaybackFailure(in: item, error: error)
                }
            },
            center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.player.currentItem === item else { return }
                    self.observeLivePlayback()
                }
            }
        ]
        if request.isLive {
            liveTVSeekableObservation = item.observe(\.seekableTimeRanges, options: [.initial, .new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.generation == attempt, self.player.currentItem === item else { return }
                    self.refreshLiveTVTimeShift()
                    self.restoreLivePosition(in: item)
                }
            }
        }
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.generation == attempt, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    // AVKit can apply a default caption selection when a prepared item becomes ready.
                    if explicitlyStartsWithSubtitlesOff { self.mediaTracks.keepEmbeddedSubtitlesOff(for: item) }
                    self.updateVideoSpeedOptions(for: item)
                case .failed:
                    self.handlePlaybackFailure(in: item, error: item.error as NSError?)
                default: break
                }
            }
        }
        if allowsVideoPlaybackSpeed {
            speedDurationObservation = item.observe(\.duration, options: [.new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.generation == attempt, self.player.currentItem === item else { return }
                    self.updateVideoSpeedOptions(for: item)
                }
            }
            defaultSpeedObservation = player.observe(\.defaultRate, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, self.generation == attempt, self.player.currentItem === item,
                          let speed = PlaybackVideoSpeed(rawValue: self.player.defaultRate),
                          self.videoPlaybackSpeedOptions.contains(speed), speed != self.videoPlaybackSpeed else { return }
                    self.videoPlaybackSpeed = speed
                    self.videoSpeedSelection.speed = speed
                }
            }
        }
        transportObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.generation == attempt else { return }
                if self.request.cinemaPreroll == .skippable {
                    self.isCinemaPrerollPlaying = self.player.timeControlStatus == .playing
                }
                self.timeChanged()
            }
        }
    }

    private func updateVideoSpeedOptions(for item: AVPlayerItem) {
        guard allowsVideoPlaybackSpeed else { return }
        let options = PlaybackVideoSpeed.options(for: item, duration: navigationDuration)
        guard nativeVideoSpeedOptions != options else { return }
        nativeVideoSpeedOptions = options
        let preference = videoSpeedSelection.speed
        videoPlaybackSpeed = options.contains(preference) ? preference : .normal
        videoPlaybackSpeed.apply(to: player)
    }

    private static let unpausePositionTolerance = 0.1

    private func considerUnpauseRewind() {
        guard !request.isAudio, !request.isLive, !startsPaused, request.unpauseRewind != .disabled,
              let item = player.currentItem else { return }
        let current = currentMediaTime
        if player.timeControlStatus == .paused {
            unpauseRewindPosition = current
            return
        }
        guard let pausedPosition = unpauseRewindPosition else { return }
        unpauseRewindPosition = nil
        guard abs(current - pausedPosition) < Self.unpausePositionTolerance, pausedPosition > 0 else { return }
        let target = max(0, pausedPosition - Double(request.unpauseRewind.rawValue))
        let attempt = generation
        Task { [weak self, weak item] in
            guard let self, let item, self.generation == attempt, self.player.currentItem === item,
                  Self.canCompleteUnpauseRewind(requestedRate: self.player.rate, position: self.currentMediaTime,
                                                anchor: current) else { return }
            await self.seekFromNavigation(to: target)
        }
    }

    static func canCompleteUnpauseRewind(requestedRate: Float, position: Double, anchor: Double) -> Bool {
        // AVPlayer can briefly report paused while a positive requested rate buffers.
        requestedRate > 0 && abs(position - anchor) < 0.5
    }

    private func mediaSelectionChanged(for item: AVPlayerItem) {
        guard player.currentItem === item else { return }
        if recordedCappedPlexSubtitle != nil || keepsDirectSplitPrimarySubtitlesOff {
            mediaTracks.keepEmbeddedSubtitlesOff(for: item)
            return
        }
        mediaTracks.synchronizeSelection(for: item)
        if let (subtitles, _) = nativeSubtitleSelection,
           item.currentMediaSelection.selectedMediaOption(in: subtitles) != nil {
            if let stream, stream.method == "Transcode", let externalID = selectedExternalSubtitle,
               externalID == stream.preferredExternalSubtitle {
                let choseSplitSidecar = stream.hasMultipleParts && stream.usesPlexPreplaySubtitle
                    && request.trackSelection?.plexSidecarSubtitle != nil
                let usesSavedCappedSRT = stream.verifiedPlexNextUpBitrate != nil
                    && externalSubtitleTracks.contains { $0.id == externalID && $0.plexSource?.format == .subrip }
                if choseSplitSidecar || usesSavedCappedSRT {
                    // AVKit can automatically select CC while starting HLS.
                    item.select(nil, in: subtitles)
                    mediaTracks.synchronizeSelection(for: item)
                    return
                }
            }
            // AVKit selected a new primary caption while an external caption was active.
            nativeSubtitleSelection = nil
            selectExternalSubtitle(nil)
        }
    }

    private func timeChanged(afterSeek: Bool = false) {
        #if os(iOS)
        confirmJellyfinHLSReconnectPlayback()
        #endif
        guard !seeking, !isFinished, prompt == nil else { return }
        if recordedCappedPlexSubtitle != nil, mediaTracks.selectedEmbeddedSubtitle != nil, let item = player.currentItem {
            // HLS can settle its legible selection after the selection notification.
            mediaTracks.keepEmbeddedSubtitlesOff(for: item)
        }
        if request.isLive {
            refreshLiveTVTimeShift()
            observeLivePlayback()
        }

        let current = currentTime
        #if MOONFIN_AETHER_COMPATIBILITY
        if current > 0, player.timeControlStatus == .playing { playedNativeFrame = true }
        #endif
        // AVPlayer also posts timeline jumps when a new asset begins playback.
        if afterSeek, !isLoading, let previous = lastObservedPlaybackTime, abs(previous - current) >= 1 {
            onActivity?()
        }
        lastObservedPlaybackTime = current
        let position = timeline.resolve(playerTime: current)
        if position.isFinished {
            finish(at: position.mediaTime, naturalPlaybackEnd: !afterSeek)
            return
        }
        if position.playerTime > current {
            // Claim the seek before scheduling it so adjacent callbacks cannot both seek.
            seeking = true
            updateSubtitleText()
            let attempt = generation
            Task {
                guard self.generation == attempt else { return }
                await seek(to: position)
            }
            return
        }

        setEditMute(position.isMuted)
        updateAudioChapter(at: position.mediaTime)
        updateAudiobookSleep(position: position.mediaTime, playing: player.timeControlStatus == .playing)
        updateAudiobookPlaybackState(at: position.mediaTime)
        if afterSeek { updateSubtitleText() }
        updateMarker(at: position.mediaTime)
        updateNextUpWindow(at: position.mediaTime)
        if canReportPosition, afterSeek || (lastPositionReport.map { Date().timeIntervalSince($0) >= 10 } ?? true) {
            reportPosition(position.mediaTime)
        }
        if startedReporting, afterSeek || (lastProgressReport.map { Date().timeIntervalSince($0) >= 10 } ?? true) {
            reportProgress()
        } else if startedReporting, lastReportedPause != isPaused {
            reportProgress()
        }
    }

    @discardableResult
    private func seek(to position: PlaybackTimeline.Position, autoplay: Bool? = nil,
                      fencesMarkerPrompts: Bool = false) async -> Bool {
        if position.isFinished {
            finish(at: position.mediaTime)
            return false
        }
        let attempt = generation
        let shouldResume = autoplay ?? (player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
        let resumeRate = player.rate > 0 ? player.rate : player.defaultRate
        let target = Self.cmTime(position.playerTime)
        seeking = true
        updateAudiobookSleep(position: currentMediaTime, playing: false)
        updateSubtitleText()
        player.pause()
        if timeline.policy?.hasActions == true { setEditMute(true) }
        for _ in 0..<2 {
            let landed = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            guard generation == attempt, !Task.isCancelled else { return false }
            if landed, timeline.policy?.skipTarget(at: currentTime) == nil {
                seeking = false
                lastObservedPlaybackTime = currentTime
                setEditMute(timeline.resolve(playerTime: currentTime).isMuted)
                updateAudioChapter(at: currentMediaTime)
                #if os(iOS)
                if fencesMarkerPrompts, let item = player.currentItem, markerSeekFence?.item == ObjectIdentifier(item) {
                    markerSeekFence?.deadline = ContinuousClock.now + Self.markerSeekQuietInterval
                }
                #endif
                updateMarker(at: currentMediaTime)
                updateNextUpWindow(at: currentMediaTime)
                updateSubtitleText()
                if shouldResume && expiredAudiobookSleep == nil { player.playImmediately(atRate: resumeRate) }
                updateAudiobookPlaybackState(at: currentMediaTime)
                if canReportPosition { reportPosition(currentMediaTime) }
                if startedReporting { reportProgress() }
                return true
            }
        }
        seeking = false
        isLoading = false
        if timeline.policy?.hasActions == true {
            resumeAfterEdit = shouldResume
            prompt = .edit("The player could not seek around an edit in this video.")
        } else {
            playbackFailed()
        }
        return false
    }

    private func setEditMute(_ muted: Bool) {
        if muted {
            if editsOriginalMute == nil { editsOriginalMute = player.isMuted }
            player.isMuted = true
        } else if let original = editsOriginalMute {
            player.isMuted = original
            editsOriginalMute = nil
        }
    }

    private func updateMarker(at position: Double) {
        guard automaticMarkerSeek == nil, !isFinished, prompt == nil else { return }
        let active: PlaybackServer.Segment?
        switch markerState.decision(at: position, in: segments, preferences: markerPreferences,
                                    allowsAdditionalKinds: supportsJellyfinAdditionalMarkers, fencesPrompt: isMarkerSeekFenced) {
        case .none:
            active = nil
        case .prompt(let segment):
            active = segment
        case .automatic(let segment):
            active = nil
            skipAutomatically(segment)
        }
        if marker != active { marker = active }
    }

    private func skipAutomatically(_ segment: PlaybackServer.Segment) {
        guard let item = player.currentItem else { return }
        let attempt = generation
        automaticMarkerSeek = Task { [weak self, weak item] in
            guard let self, generation == attempt, !Task.isCancelled else { return }
            if let item, player.currentItem === item, !seeking, !isFinished, prompt == nil,
               segment.range.contains(currentMediaTime) {
                reportCreditsSkip(segment)
                if await seekFromNavigation(to: segment.skipTarget, reportsActivity: false),
                   generation == attempt, !Task.isCancelled {
                    #if os(iOS)
                    recordAutomaticCreditsLanding(segment, on: item)
                    #endif
                }
            }
            guard generation == attempt, !Task.isCancelled else { return }
            automaticMarkerSeek = nil
            updateMarker(at: currentMediaTime)
        }
    }

    #if os(iOS)
    private func recordAutomaticCreditsLanding(_ segment: PlaybackServer.Segment, on item: AVPlayerItem) {
        guard UIDevice.current.userInterfaceIdiom == .phone, request.serverKind == .jellyfin,
              request.localURL == nil, !request.authorization.isEmpty, startedReporting,
              !player.isExternalPlaybackActive, creditsNextUpPlayerItem === item,
              segment.type.caseInsensitiveCompare("Outro") == .orderedSame,
              let stream, stream.method == "DirectPlay", !stream.usesServerEncoder, stream.liveStreamID == nil,
              stream.sourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame,
              stream.sessionID?.isEmpty == false, let origin = request.serverURL,
              PlaybackHTTP.sameOrigin(origin, stream.url), let duration = nextUpTimeline.duration else { return }
        let landing = nextUpTimeline.resolve(mediaTime: segment.skipTarget)
        let playableEnd = timeline.policy?.lastPlayableBoundary(through: duration) ?? duration
        guard !landing.isFinished, currentMediaTime >= landing.mediaTime,
              playableEnd - currentMediaTime > 5 else { return }
        automaticCreditsLandedItem = item
    }
    #endif

    private var supportsJellyfinAdditionalMarkers: Bool {
        #if os(iOS)
        if request.jellyfinOfflineMarkers != nil { return !player.isExternalPlaybackActive }
        guard UIDevice.current.userInterfaceIdiom == .phone, request.serverKind == .jellyfin,
              request.isMovie || request.isEpisode, request.localURL == nil, request.activeRecording == nil,
              !request.authorization.isEmpty, let origin = request.serverURL, let stream,
              stream.method == "DirectPlay", !stream.usesServerEncoder, stream.liveStreamID == nil,
              stream.sessionID?.isEmpty == false, stream.sourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame,
              PlaybackHTTP.sameOrigin(origin, stream.url), player.currentItem != nil else { return false }
        return !player.isExternalPlaybackActive
        #else
        return false
        #endif
    }

    private var allowsMarkers: Bool {
        request.supportsMediaSegments && !request.isLive && !request.isAudio && !startsPaused && request.cinemaPreroll == nil
    }

    private var enablesIntroOrCredits: Bool {
        PlaybackMarkerKind.introAndCredits.contains { markerPreferences[$0] != .disabled }
    }

    private func loadMarkers(attempt: Int) {
        guard allowsMarkers else { return }
        #if os(iOS)
        if let markers = request.jellyfinOfflineMarkers, let item = player.currentItem,
           let asset = item.asset as? AVURLAsset, asset.url.standardizedFileURL == request.localURL?.standardizedFileURL {
            markerTask?.cancel()
            markerTask = Task {
                guard let duration = try? await asset.load(.duration), !Task.isCancelled,
                      generation == attempt, player.currentItem === item, !player.isExternalPlaybackActive,
                      markers.matches(request, duration: duration.seconds) else { return }
                segments = markers.segments
                timeChanged()
            }
            return
        }
        #endif
        guard request.serverKind != .emby, let server else { return }
        let includesIntroAndCredits = enablesIntroOrCredits
        let includesAdditionalMarkers = supportsJellyfinAdditionalMarkers && PlaybackMarkerKind.allCases.contains {
            !$0.isIntroOrCredits && markerPreferences[$0] != .disabled
        }
        guard includesIntroAndCredits || includesAdditionalMarkers else { return }
        let runtime = stream?.runtime
        let item = player.currentItem
        markerTask?.cancel()
        markerTask = Task {
            guard let loaded = try? await server.loadSegments(runtime: runtime, includesAdditionalJellyfinMarkers: includesAdditionalMarkers,
                                                              preservesIntroAndCredits: includesIntroAndCredits),
                  generation == attempt, !Task.isCancelled,
                  !includesAdditionalMarkers || player.currentItem === item else { return }
            segments = loaded
            timeChanged()
        }
    }

    private func loadNavigation(for asset: AVAsset, stream: PlaybackServer.Stream, attempt: Int) {
        guard !request.isLive else { return }
        navigationLoaded = false
        #if os(tvOS)
        tvAlternateEditionChapters = []
        verifiedTVAlbumChapterRead = false
        #endif
        if request.localURL != nil, !request.offlineChapters.isEmpty {
            let saved = PlaybackNavigationMetadata(chapters: request.offlineChapters, runtime: navigationDuration)
            if !saved.chapters.isEmpty {
                setNavigation(saved)
                return
            }
        }
        let client: PlaybackNavigationClient?
        if let baseURL = server?.baseURL,
           let kind = request.serverKind, kind == .jellyfin || kind == .emby {
            client = PlaybackNavigationClient(
                baseURL: baseURL, authorization: request.authorization, userID: request.userID,
                itemID: request.itemID, sourceID: stream.sourceID, serverKind: kind
            )
        } else {
            client = nil
        }
        navigationClient = client
        #if os(iOS)
        jellyfinTimelineScrub = nil
        jellyfinTimelineScope = nil
        jellyfinTimelineSheets.removeAll()
        #endif
        navigationTask?.cancel()
        let includeMarkers = allowsMarkers && enablesIntroOrCredits && request.serverKind == .emby
        #if os(tvOS)
        let includeChapterArtwork = supportsTVChapterArtwork(for: stream)
        #else
        let includeChapterArtwork = false
        #endif
        navigationTask = Task {
            let loaded = await client?.load(runtime: stream.runtime, includePreviews: !request.isAudio,
                                            includeMarkers: includeMarkers, includeChapterArtwork: includeChapterArtwork)
                ?? PlaybackNavigationMetadata()
            guard generation == attempt, !Task.isCancelled else { return }
            #if os(tvOS)
            let metadata = await tvAlbumChapterNavigation(loaded, for: asset, stream: stream, client: client, attempt: attempt)
            guard generation == attempt, !Task.isCancelled else { return }
            #else
            let metadata = loaded
            #endif
            #if os(iOS)
            if request.isAudio, request.localURL == nil, !request.isAudiobook, !metadata.chapters.isEmpty, let client {
                // Classify before exposing chapters so a Music track never inherits the saved audiobook speed.
                let fromMusicLibrary = await client.isInMusicLibrary()
                guard generation == attempt, !Task.isCancelled else { return }
                confirmedMusicLibrary = fromMusicLibrary
            }
            if client?.serverKind == .jellyfin, case .grid = metadata.previewManifest {
                jellyfinTimelineScope = UUID()
            }
            #endif
            setNavigation(metadata)
            #if os(tvOS)
            if PlaybackNavigationClient.matchesTVAlternateChapterStream(stream, request: request),
               let chapters = await client?.loadTVAlternateEditionChapters(), !Task.isCancelled,
               generation == attempt, player.currentItem?.asset === asset {
                tvAlternateEditionChapters = chapters
            }
            #endif
            if includeMarkers, player.currentItem?.asset === asset {
                segments = metadata.embyMarkers
                timeChanged()
            }
            guard metadata.chapters.isEmpty, request.localURL != nil else { return }
            let chapters = await PlaybackNavigationImages.localChapters(for: asset)
            guard generation == attempt, !Task.isCancelled else { return }
            setNavigation(PlaybackNavigationMetadata(chapters: chapters, previewManifest: metadata.previewManifest,
                                                     runtime: navigationDuration))
        }
    }

    #if os(tvOS)
    private func tvAlbumChapterNavigation(_ metadata: PlaybackNavigationMetadata, for asset: AVAsset,
                                          stream: PlaybackServer.Stream, client: PlaybackNavigationClient?,
                                          attempt: Int) async -> PlaybackNavigationMetadata {
        func authorizesInstalledAsset() -> Bool {
            guard generation == attempt, !Task.isCancelled, player.currentItem?.asset === asset,
                  let activeStream = self.stream, activeStream.sessionID == stream.sessionID,
                  activeStream.url == stream.url,
                  isExactJellyfinMusicDirectStream(activeStream) || server?.isCanonicalTVAlbumEncoder(activeStream) == true
            else { return false }
            return authorizesTVAlbumChapterRead()
        }

        guard authorizesInstalledAsset(), let sourceID = metadata.canonicalChapterSourceID,
              sourceID.caseInsensitiveCompare(request.itemID) == .orderedSame,
              stream.sourceID?.caseInsensitiveCompare(sourceID) == .orderedSame else { return metadata }
        let chapters: [PlaybackChapter]
        if metadata.chapters.isEmpty {
            // Stock Jellyfin may omit Audio chapters even though the exact served asset contains them.
            guard let embedded = try? await PlaybackNavigationImages.embeddedChapters(for: asset),
                  authorizesInstalledAsset() else { return metadata }
            chapters = embedded
        } else {
            guard metadata.verifiedChapterSourceID?.caseInsensitiveCompare(sourceID) == .orderedSame else { return metadata }
            chapters = metadata.chapters
        }
        if server?.isCanonicalTVAlbumEncoder(stream) == true {
            guard chapters.isEmpty, let client, await client.isInMusicLibrary(), authorizesInstalledAsset() else { return metadata }
        } else if !chapters.isEmpty {
            guard let client, await client.isInMusicLibrary(), authorizesInstalledAsset() else { return metadata }
            confirmedMusicLibrary = true
        }
        verifiedTVAlbumChapterRead = true
        guard metadata.chapters.isEmpty, !chapters.isEmpty else { return metadata }
        return PlaybackNavigationMetadata(chapters: chapters, previewManifest: metadata.previewManifest,
                                          runtime: navigationDuration, embyMarkers: metadata.embyMarkers,
                                          verifiedChapterSourceID: sourceID, chapterArtwork: metadata.chapterArtwork,
                                          canonicalChapterSourceID: sourceID)
    }
    #endif

    private func setNavigation(_ metadata: PlaybackNavigationMetadata) {
        navigation = metadata
        navigationLoaded = true
        updateAudioChapter(at: navigationPosition)
    }

    private func updateAudioChapter(at position: Double) {
        guard request.isAudio else { return }
        let chapter = navigation.audioChapter(at: position)
        if currentAudioChapter != chapter { currentAudioChapter = chapter }
    }

    private func removeBoundaryObserver() {
        guard let boundaryObserver else { return }
        player.removeTimeObserver(boundaryObserver)
        self.boundaryObserver = nil
    }

    private func removeItemObservers() {
        unpauseRewindPosition = nil
        mediaTracks.reset()
        if let periodicObserver {
            player.removeTimeObserver(periodicObserver)
            self.periodicObserver = nil
        }
        removeBoundaryObserver()
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        notificationObservers.removeAll()
        statusObservation = nil
        speedDurationObservation = nil
        defaultSpeedObservation = nil
        nativeVideoSpeedOptions = []
        liveTVSeekableObservation = nil
        transportObservation = nil
        liveTVTimeShift = nil
        isSeekingLiveTV = false
    }

    private func watchLiveStream(_ stream: PlaybackServer.Stream, autoplay: Bool) {
        guard request.isLive, !startsPaused, request.localURL == nil,
              request.serverKind == .jellyfin || request.serverKind == .emby,
              stream.url.pathExtension.lowercased() == "m3u8" else { return }
        liveRecovery.openedHLS = true
        liveRecovery.wantsPlayback = autoplay
        liveRecovery.terminal = false
        liveRecovery.phase = .opening
        liveRecovery.lastMediaTime = nil
        liveRecovery.method = stream.method
        armLiveRecoveryWatch(after: liveRecoveryTiming.firstFrame)
    }

    private func updateLivePlaybackIntent() {
        guard liveRecovery.openedHLS, !isLoading, !seeking, !isFinished, prompt == nil else { return }
        liveRecovery.wantsPlayback = player.timeControlStatus != .paused
        if liveRecovery.wantsPlayback {
            if liveRecovery.terminal { scheduleLiveFailureRecovery() }
            else { observeLivePlayback() }
        } else {
            liveRecovery.budget.interrupted()
            cancelLiveRecoveryWatch()
            liveRecoveryAttempt = nil
        }
    }

    private func observeLivePlayback() {
        guard liveRecovery.openedHLS, liveRecovery.wantsPlayback, !seeking, !isFinished, prompt == nil else { return }
        guard !liveRecovery.terminal else { return }
        if player.timeControlStatus == .playing, let item = player.currentItem {
            let time = currentTime
            let previous = liveRecovery.lastMediaTime
            liveRecovery.lastMediaTime = time
            restoreLivePosition(in: item)
            if let previous, time > previous {
                liveRecovery.phase = .steady
                liveRecoveryAttempt = nil
                cancelLiveRecoveryWatch()
                liveRecovery.budget.recordProgress(at: ContinuousClock.now, timing: liveRecoveryTiming)
            }
        } else if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            liveRecovery.budget.interrupted()
            let timeout: Duration = switch liveRecovery.phase {
            case .opening: liveRecoveryTiming.firstFrame
            case .resumed: liveRecoveryTiming.afterResume
            case .steady: liveRecoveryTiming.midStream
            }
            armLiveRecoveryWatch(after: timeout)
        }
    }

    private func handleLiveFailure(in item: AVPlayerItem) -> Bool {
        guard liveRecovery.openedHLS, player.currentItem === item, !isFinished, prompt == nil else { return false }
        liveRecovery.terminal = true
        liveRecovery.budget.interrupted()
        if liveRecovery.wantsPlayback { scheduleLiveFailureRecovery() }
        return true
    }

    private func scheduleLiveFailureRecovery() {
        guard liveRecoveryWork == nil else { return }
        cancelLiveRecoveryWatch()
        armLiveRecoveryWatch(after: liveRecovery.budget.delay(at: ContinuousClock.now, timing: liveRecoveryTiming))
    }

    private func armLiveRecoveryWatch(after delay: Duration) {
        guard liveRecoveryWatch == nil, liveRecoveryWork == nil, liveRecovery.wantsPlayback else { return }
        let attempt = generation
        liveRecoveryWatch = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.generation == attempt, !Task.isCancelled else { return }
            self.liveRecoveryWatch = nil
            self.beginLiveRecovery()
        }
    }

    private func cancelLiveRecoveryWatch() {
        liveRecoveryWatch?.cancel()
        liveRecoveryWatch = nil
    }

    private func beginLiveRecovery() {
        guard liveRecovery.wantsPlayback, liveRecoveryWork == nil, !isFinished, prompt == nil,
              liveRecovery.terminal || player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
        let now = ContinuousClock.now
        let delay = liveRecovery.budget.delay(at: now, timing: liveRecoveryTiming)
        if delay > .zero {
            armLiveRecoveryWatch(after: delay)
            return
        }
        let action = liveRecovery.budget.begin(at: now, canResume: !liveRecovery.terminal, timing: liveRecoveryTiming)
        if action == .exhausted {
            giveUpLiveRecovery()
            return
        }

        liveRecoveryAttempt = liveRecovery.budget.attempts
        let attempt = generation
        liveRecoveryWork = Task { [weak self] in
            guard let self else { return }
            await self.runLiveRecovery(action, attempt: attempt)
        }
    }

    private func runLiveRecovery(_ action: LiveTVRecoveryBudget.Action, attempt: Int) async {
        var reopenedInPlace = false
        if action == .resumeWindow, !seeking, let item = player.currentItem,
           let window = liveTVWindow(for: item),
           let target = window.target(for: .position(currentTime), from: currentTime) {
            reopenedInPlace = await seekLiveTV(to: target, in: item, resume: true, timeout: liveRecoveryTiming.debounce)
        }
        guard generation == attempt, !Task.isCancelled else { return }
        if !reopenedInPlace { await retuneLiveStream(escalate: action == .escalate, attempt: attempt) }
        guard generation == attempt, !Task.isCancelled else { return }
        liveRecoveryWork = nil
        liveRecovery.budget.finished(at: ContinuousClock.now)
        guard prompt == nil else { return }
        if liveRecovery.terminal {
            if action == .escalate { giveUpLiveRecovery() }
            else { scheduleLiveFailureRecovery() }
        } else if reopenedInPlace {
            liveRecovery.phase = .resumed
            armLiveRecoveryWatch(after: liveRecoveryTiming.afterResume)
        } else {
            armLiveRecoveryWatch(after: liveRecoveryTiming.firstFrame)
        }
    }

    private func retuneLiveStream(escalate: Bool, attempt: Int) async {
        guard let server, liveRecovery.wantsPlayback else { return }
        if liveRecovery.retainedPosition == nil, let window = liveTVTimeShift?.window, !window.isAtLive(at: currentTime) {
            liveRecovery.retainedPosition = LiveTVRecoveryPosition(behindLive: window.behindLive(at: currentTime),
                                                                 programmeDate: player.currentItem?.currentDate())
        }
        let position = currentMediaTime
        let previous = stream
        let requiresConfirmedRetirement: Bool
        #if os(iOS)
        requiresConfirmedRetirement = UIDevice.current.userInterfaceIdiom == .phone && startedReporting
            && !player.isExternalPlaybackActive && previous.map(server.isExactJellyfinLiveRecoveryStream) == true
        #else
        requiresConfirmedRetirement = false
        #endif
        if requiresConfirmedRetirement { liveRecoveryOriginal = previous }
        let original = liveRecoveryOriginal
        isLoading = true
        removeItemObservers()
        player.pause()
        if startedReporting {
            reportProgress(.stop, at: position, requiresAcceptedJellyfinStop: requiresConfirmedRetirement,
                           refusesJellyfinStopRedirects: requiresConfirmedRetirement, releaseAfterStop: !requiresConfirmedRetirement)
        } else if let previous {
            release(stream: previous, from: server)
        }
        // Recovery owns the old reference while Stop and Close settle, even after the viewer leaves.
        startedReporting = false
        canReportPosition = false
        stream = nil
        replaceNativeItem(with: nil)
        lastObservedPlaybackTime = nil
        if requiresConfirmedRetirement, let previous {
            guard await confirmAutomaticLiveRetirement(previous, server: server, attempt: attempt) else { return }
        } else {
            _ = await reportTask?.value
        }
        guard generation == attempt, !Task.isCancelled else { return }

        do {
            let force = forceTranscoding || (escalate && liveRecovery.method != "DirectPlay")
            let replacement = try await server.resolve(forceTranscoding: force, initialTime: 0,
                                                       quality: qualityOverride, timeout: 30, recoveringLiveStream: original)
            guard generation == attempt, !Task.isCancelled else {
                release(stream: replacement, from: server)
                return
            }
            guard replacement.url.pathExtension.lowercased() == "m3u8" else {
                release(stream: replacement, from: server)
                liveRecovery.terminal = true
                return
            }
            stream = replacement
            liveRecoveryOriginal = nil
            liveRecovery.terminal = false
            await install(stream: replacement, policy: nil, initialTime: 0, attempt: attempt)
        } catch {
            guard generation == attempt, !Task.isCancelled else { return }
            liveRecovery.terminal = true
        }
    }

    private func confirmAutomaticLiveRetirement(_ original: PlaybackServer.Stream, server: PlaybackServer, attempt: Int) async -> Bool {
        let stopped = await reportTask?.value == true
        var closed = false
        if stopped {
            release(stream: original, from: server, refusesLiveCloseRedirects: true)
            closed = await reportTask?.value == true
        }
        guard generation == attempt, !Task.isCancelled else {
            if !closed { release(stream: original, from: server) }
            return false
        }
        guard closed else {
            // Offer the existing Retry or Close actions without automatically allocating another tuner.
            stream = original
            startedReporting = !stopped
            liveRecovery.wantsPlayback = false
            liveRecoveryAttempt = nil
            isLoading = false
            prompt = .playback("The server didn’t confirm that the old channel closed.", canTranscode: false)
            return false
        }
        return true
    }

    private func restoreLivePosition(in item: AVPlayerItem) {
        guard let position = liveRecovery.retainedPosition, !liveRecovery.terminal, !seeking,
              item === player.currentItem, item.status == .readyToPlay,
              let window = LiveTVSeekWindow(ranges: item.seekableTimeRanges.map(\.timeRangeValue), minimumDuration: 0.5) else { return }
        liveRecovery.retainedPosition = nil
        guard let target = position.target(in: window, currentTime: currentTime, currentDate: item.currentDate()) else { return }
        let attempt = generation
        Task { [weak self] in
            guard let self, self.generation == attempt, self.player.currentItem === item, !self.seeking else { return }
            _ = await self.seekLiveTV(to: target, in: item, resume: false, timeout: self.liveRecoveryTiming.debounce)
        }
    }

    private func giveUpLiveRecovery() {
        stop()
        isLoading = false
        prompt = .playback("The live channel stopped responding.", canTranscode: false)
    }

    private func handlePlaybackFailure(in item: AVPlayerItem, error: NSError?) {
        if handleLiveFailure(in: item) { return }
        #if os(iOS)
        if handleJellyfinHLSConnectionLoss(in: item, error: error) { return }
        #endif
        playbackFailed()
    }

    #if os(iOS)
    private func handleJellyfinHLSConnectionLoss(in item: AVPlayerItem, error: NSError?) -> Bool {
        if jellyfinHLSReconnect != nil { return true }
        let isCanonicalEpisode = request.isEpisode && request.episodeContext?.seasonID?.isEmpty == false
            && request.episodeContext?.episodeNumber != nil
            && [request.mediaSourceID, request.trackSelection?.sourceID].compactMap { $0 }.allSatisfy {
                $0.caseInsensitiveCompare(request.itemID) == .orderedSame
            }
        guard UIDevice.current.userInterfaceIdiom == .phone, request.isMovie || isCanonicalEpisode, !startsPaused,
              request.trackSelection?.subtitles == .off, !player.isExternalPlaybackActive,
              !isLoading, !isFinished, !seeking, !hasTemporaryNavigationPause, prompt == nil,
              !isChangingStreamingQuality, !isSwitchingBurnedSubtitle, selectedBurnedSubtitleID == nil,
              selectedExternalSubtitle == nil, selectedSecondaryExternalSubtitle == nil,
              streamingQuality == .automatic, !forceTranscoding, startedReporting,
              let server, let original = stream, original.partOffset == 0,
              original.sourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame,
              original.preferredExternalSubtitle == nil, server.jellyfinCleanHLSAudioTrack(in: original) != nil,
              Self.jellyfinHLSNetworkError(error) == .networkConnectionLost else { return false }

        let attempt = generation
        let position = currentMediaTime
        let autoplay = jellyfinHLSWantsPlayback
        jellyfinHLSStablePlaybackSince = nil
        let deadline = jellyfinHLSReconnectDeadline ?? (ContinuousClock.now + .seconds(120))
        jellyfinHLSReconnectDeadline = deadline
        isReconnectingJellyfinHLS = true
        isLoading = true
        jellyfinHLSReconnect = Task { [weak self, weak item] in
            guard let self, let item else { return }
            await self.reopenJellyfinHLS(original, item: item, server: server, position: position,
                                            autoplay: autoplay, deadline: deadline, attempt: attempt)
        }
        return true
    }

    private func reopenJellyfinHLS(_ original: PlaybackServer.Stream, item: AVPlayerItem, server: PlaybackServer,
                                       position: Double, autoplay: Bool, deadline: ContinuousClock.Instant,
                                       attempt: Int) async {
        defer {
            if generation == attempt {
                jellyfinHLSReconnect = nil
                isReconnectingJellyfinHLS = false
                isLoading = false
            }
        }

        var delay = Duration.seconds(1)
        while ContinuousClock.now + delay < deadline {
            guard (try? await Task.sleep(for: delay)) != nil,
                  generation == attempt, player.currentItem === item, !Task.isCancelled else { return }
            delay = min(.seconds(15), delay * 2)
            let replacement: PlaybackServer.Stream
            do {
                replacement = try await server.replacingJellyfinHLSQuality(.automatic, in: original, retaining: nil,
                                                                           position: position)
            } catch {
                guard generation == attempt, !Task.isCancelled else { return }
                if Self.jellyfinHLSNetworkError(error as NSError) != nil { continue }
                break
            }

            var prepared: PreparedItem
            do {
                guard generation == attempt, player.currentItem === item, !Task.isCancelled else {
                    throw CancellationError()
                }
                prepared = try await prepareItem(for: replacement)
                guard try await prepared.playerItem.asset.load(.isPlayable),
                      let off = await PreparedNativeSubtitleOff(asset: prepared.playerItem.asset),
                      off.apply(to: prepared.playerItem) else {
                    throw PlaybackFailure("The server could not prepare a compatible stream.")
                }
                prepared.jellyfinHLSReplacementSubtitleOff = off
                guard generation == attempt, player.currentItem === item, !Task.isCancelled,
                      startedReporting, !seeking, prompt == nil else { throw CancellationError() }
            } catch {
                // Close cancels recovery while this attempt still owns the unused encoder.
                _ = await Task { await server.release(replacement) }.value
                guard generation == attempt, !Task.isCancelled else { return }
                if Self.jellyfinHLSNetworkError(error as NSError) != nil { continue }
                break
            }

            // Only this transaction may Stop the original and release its exact encoder.
            do {
                try await adoptJellyfinHLSRendition(replacement, replacing: original, using: server, prepared: prepared,
                                                    item: item, attempt: attempt, retainsSubtitle: false,
                                                    reconnectAutoplay: autoplay)
                return
            } catch {
                _ = await Task { await server.release(replacement) }.value
                break
            }
        }

        guard generation == attempt, player.currentItem === item, !Task.isCancelled else { return }
        playbackFailed(at: position)
    }

    private static func jellyfinHLSNetworkError(_ error: NSError?) -> URLError.Code? {
        var error = error
        for _ in 0..<8 {
            guard let current = error else { return nil }
            if current.domain == NSURLErrorDomain {
                let code = URLError.Code(rawValue: current.code)
                switch code {
                case .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .timedOut:
                    return code
                default:
                    return nil
                }
            }
            error = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }

    private func confirmJellyfinHLSReconnectPlayback() {
        guard jellyfinHLSReconnectDeadline != nil else { return }
        guard jellyfinHLSReconnect == nil, player.timeControlStatus == .playing else {
            jellyfinHLSStablePlaybackSince = nil
            return
        }
        let now = ContinuousClock.now
        let since = jellyfinHLSStablePlaybackSince ?? now
        if now - since >= .seconds(30) {
            jellyfinHLSReconnectDeadline = nil
            jellyfinHLSStablePlaybackSince = nil
        } else {
            jellyfinHLSStablePlaybackSince = since
        }
    }
    #endif

    private func playbackFailed(at position: Double? = nil) {
        guard !isFinished else { return }
        if prompt != nil { return }
        #if MOONFIN_AETHER_COMPATIBILITY
        compatibilityError = player.currentItem?.error as NSError?
        #endif
        fallbackPosition = position ?? (currentMediaTime > 0 ? currentMediaTime : fallbackPosition)
        isLoading = false
        prompt = .playback("The native player could not play this stream.", canTranscode: canTranscode)
        liveTVTimeShift = nil
        updateSubtitleText()
        player.pause()
    }

    private var nextUpTimeline: PlaybackTimeline {
        var result = timeline
        if result.duration == nil, result.offset == 0 {
            result.duration = navigationDuration
            #if MOONFIN_AETHER_COMPATIBILITY
            if let playback = compatibilityPlayback { result.duration = playback.engine.duration }
            #endif
        }
        return result
    }

    var isMarkerSeekFenced: Bool {
        #if os(iOS)
        guard let item = player.currentItem, let markerSeekFence,
              markerSeekFence.item == ObjectIdentifier(item) else { return false }
        return ContinuousClock.now < markerSeekFence.deadline
        #else
        return false
        #endif
    }

    private func updateNextUpWindow(at sourceTime: Double) {
        guard observesNextUp, !request.isAudio, !request.isLive, request.cinemaPreroll == nil else { return }
        let window = isMarkerSeekFenced ? .outside : nextUpTimeline.nextUpWindow(at: sourceTime)
        if window != nextUpWindow { nextUpWindow = window }
    }

    func finishFromNextUp(display: PlaybackNextUpDisplay) -> Bool {
        finishFromNextUp(display: display, duringCredits: false)
    }

    var creditsNextUpPlayerItem: AVPlayerItem? {
        guard request.supportsTimedNextUpPreview, request.isEpisode, !isLoading, !isFinished, prompt == nil else { return nil }
        return player.currentItem
    }

    func finishFromCreditsNextUp(display: PlaybackNextUpDisplay, item: AVPlayerItem) -> Bool {
        guard creditsNextUpPlayerItem === item else { return false }
        return finishFromNextUp(display: display, duringCredits: true)
    }

    private func finishFromNextUp(display: PlaybackNextUpDisplay, duringCredits: Bool) -> Bool {
        let previewTimeline = nextUpTimeline
        guard observesNextUp else { return false }
        if isFinished { return true }
        guard !seeking, !isLoading, prompt == nil,
              display.includes(duringCredits ? .credits : previewTimeline.nextUpWindow(at: currentMediaTime)),
              let duration = previewTimeline.duration else { return false }
        #if MOONFIN_AETHER_COMPATIBILITY
        compatibilityPlayback?.engine.pause()
        #endif
        finish(at: duration, trigger: duringCredits ? .creditsNextUp : .nextUpPreview)
        return true
    }

    private enum FinishTrigger {
        case playbackEnd, nextUpPreview, creditsNextUp
    }

    #if os(iOS)
    private var isExactJellyfinDownloadedEpisodePredecessor: Bool {
        guard request.isEpisode, request.serverKind == .jellyfin, request.supportsTimedNextUpPreview,
              request.trackSelection?.isExplicit != true, request.jellyfinSeriesAudioStartup == nil,
              request.jellyfinSeriesPrimarySubtitleStartup == nil, recordedEpisodeTracks.isEmpty,
              selectedSecondaryExternalSubtitle == nil, selectedExternalSubtitle == nil,
              player.currentItem?.status == .readyToPlay,
              let origin = request.serverURL, let stream, stream.method == "DirectPlay",
              !stream.usesServerEncoder, stream.liveStreamID == nil, stream.sessionID?.isEmpty == false,
              stream.sourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame,
              PlaybackHTTP.sameOrigin(origin, stream.url) else { return false }
        return true
    }
    #endif

    private func finish(at time: Double, trigger: FinishTrigger = .playbackEnd, naturalPlaybackEnd: Bool = false) {
        if updateAudiobookSleep(position: time, playing: false, reachedEnd: true) || expiredAudiobookSleep != nil {
            audiobookSleepFinishedAt = time
            return
        }
        cancelAudiobookSleep()
        let carriesEpisodePGS = trigger != .nextUpPreview
        let includesEligibleIPhonePGS = carriesEpisodePGS && request.supportsTimedNextUpPreview
        finishedJellyfinPrimarySubtitle = observesNextUp
            ? activeJellyfinPrimarySubtitleForHandoff(includingIPhoneExternalPGS: includesEligibleIPhonePGS) : nil
        let carriesJellyfinNextUpTracks = observesNextUp && carriesEpisodePGS && canCarryJellyfinNextUpTracks()
        #if os(iOS)
        if carriesJellyfinNextUpTracks,
           case .direct(let selection, .some(let subtitle)) = jellyfinEpisodeStepIntent() {
            finishedJellyfinDirectEpisodeText = (selection, subtitle)
        }
        #endif
        finishedJellyfinEmbeddedTracks = carriesJellyfinNextUpTracks ? activeJellyfinEmbeddedPGSTracks() : nil
        #if os(iOS) || os(tvOS)
        if let audio = activeJellyfinHLSAudioForEmbeddedPGSHandoff(finishedJellyfinEmbeddedTracks) {
            finishedJellyfinEmbeddedTracks?.audio = audio
        }
        #endif
        #if os(iOS) || os(tvOS)
        finishedJellyfinHLSAudio = trigger == .playbackEnd && carriesJellyfinNextUpTracks
            ? activeJellyfinHLSAudioForHandoff() : nil
        #endif
        #if os(iOS) || os(tvOS)
        let externalSubRip = carriesJellyfinNextUpTracks ? activeJellyfinHLSExternalSubRipForHandoff() : nil
        finishedJellyfinHLSExternalSubRip = externalSubRip?.subtitle
        if let externalSubRip { finishedJellyfinHLSAudio = externalSubRip.audio }
        #endif
        finishedPlexNextUpFile = verifiedPlexNextUpFile
        finishedPlexNextUpSplitChild = verifiedPlexNextUpSplitChild
        if finishedPlexNextUpFile != nil {
            if request.maxStreamingBitrate == nil {
                let tracks = episodeTrackSelection
                finishedPlexNextUpTracks = tracks.isEmpty ? nil : tracks
            } else {
                let audio = recordedCappedPlexAudio ?? request.requiredPlexNextUpAudio
                let tracks = PlaybackEpisodeTrackSelection(audio: audio, subtitle: cappedPlexEpisodeSubtitle)
                finishedPlexNextUpTracks = tracks.isEmpty ? nil : tracks
            }
        }
        #if os(tvOS)
        finishedExactTVAlbumEncoder = trigger == .playbackEnd && startedReporting && usesExactTVAlbumEncoder
        finishedExactJellyfinMusicDirectPlay = trigger == .playbackEnd && startedReporting && isExactJellyfinMusicDirectPlay
        #elseif os(iOS)
        finishedExactJellyfinMusicDirectPlay = trigger == .playbackEnd && startedReporting
            && offersChapterlessAlbumTransport && !player.isExternalPlaybackActive
        finishedExactJellyfinEpisodeForOriginal = (naturalPlaybackEnd || trigger == .creditsNextUp) && startedReporting
            && isExactJellyfinDownloadedEpisodePredecessor && canUseDownloadedJellyfinNextUp()
        #endif
        isFinished = true
        nextUpWindow = .outside
        liveTVTimeShift = nil
        resetExternalSubtitles()
        player.pause()
        if startedReporting {
            let confirmsCappedEncoder = observesNextUp && request.maxStreamingBitrate != nil
                && (finishedPlexNextUpFile != nil || finishedPlexNextUpSplitChild?.isCapped == true)
            let confirmsTVRadioStop = finishedExactJellyfinMusicDirectPlay && requiresExactTVAlbumRadioStop()
            reportProgress(.stop, at: time, confirmsPlexEncoderRelease: confirmsCappedEncoder,
                           requiresAcceptedJellyfinStop: finishedExactTVAlbumEncoder || finishedExactJellyfinEpisodeForOriginal || confirmsTVRadioStop,
                           refusesJellyfinStopRedirects: finishedExactJellyfinEpisodeForOriginal || confirmsTVRadioStop,
                           requiresAcceptedJellyfinEncoderRelease: finishedExactTVAlbumEncoder
                               || finishedJellyfinEmbeddedTracks != nil || finishedJellyfinHLSAudio != nil)
        } else if let server, let stream {
            release(stream: stream, from: server)
        }
        startedReporting = false
        stream = nil
        reportPosition(time)
        canReportPosition = false
        setEditMute(false)
        isLoading = false
        marker = nil
    }

    #if os(iOS) || os(tvOS)
    private enum JellyfinHLSHandoffSubtitle {
        case off, embeddedPGS, externalSubRip
    }

    private func activeJellyfinHLSAudioForEmbeddedPGSHandoff(_ tracks: PlaybackEpisodeTrackSelection?)
        -> PlaybackEpisodeTrackIdentity? {
        guard case .jellyfinEmbeddedPGS(.some(_)) = tracks?.subtitle else { return nil }
        return activeJellyfinHLSAudioForHandoff(retaining: .embeddedPGS)
    }

    private func activeJellyfinHLSAudioForHandoff(retaining subtitle: JellyfinHLSHandoffSubtitle = .off)
        -> PlaybackEpisodeTrackIdentity? {
        guard startedReporting, let chosen = chosenJellyfinHLSAudio, let stream, stream.sessionID == chosen.session,
              let item = player.currentItem, let menu = server?.jellyfinHLSAudio(in: stream),
              let active = menu.tracks.first(where: { $0.id == menu.selected }),
              JellyfinSeriesAudioChoices.identity(of: active) == chosen.track else { return nil }
        mediaTracks.synchronizeSelection(for: item)
        guard selectedEmbeddedSubtitle == nil, selectedSecondaryExternalSubtitle == nil,
              selectedBurnedSubtitleID == nil else { return nil }
        switch subtitle {
        case .off:
            guard chosen.captionsOff, request.trackSelection?.subtitles == .off,
                  selectedExternalSubtitle == nil else { return nil }
        case .embeddedPGS, .externalSubRip:
            guard JellyfinSeriesAudioChoices.match(chosen.track, in: menu.tracks)?.id == active.id else { return nil }
            switch (subtitle, activeJellyfinHLSAudioSubtitle(in: stream)) {
            case (.embeddedPGS, .embeddedPGS), (.externalSubRip, .externalSubRip): break
            default: return nil
            }
        }
        return chosen.track
    }
    #endif

    #if os(iOS) || os(tvOS)
    private func activeJellyfinHLSExternalSubRipForHandoff()
        -> (audio: PlaybackEpisodeTrackIdentity, subtitle: PlaybackEpisodeTrackIdentity)? {
        guard offersJellyfinHLSExternalSubRipHandoff, permitsEpisodeTracks, let stream,
              case .externalSubRip(let sidecar) = activeJellyfinHLSAudioSubtitle(in: stream),
              externalSubtitleTracks.contains(sidecar), let subtitle = sidecar.episodeIdentity,
              recordedEpisodeTracks.subtitle == .track(subtitle),
              let audio = activeJellyfinHLSAudioForHandoff(retaining: .externalSubRip) else { return nil }
        return (audio, subtitle)
    }
    #endif

    private func rememberJellyfinStartupEmbeddedSubtitle(_ identity: PlaybackEpisodeTrackIdentity?, verifiesEpisodeStep: Bool) {
        #if os(tvOS)
        if verifiesEpisodeStep {
            // Native step inheritance is independent of the user's choices in the Episodes browser.
            tvDirectJellyfinEpisodeStepEmbeddedText = identity
            return
        }
        #endif
        rememberEpisodeSubtitle(identity.map(PlaybackEpisodeTrackSelection.Subtitle.track))
    }

    private func activeJellyfinPrimarySubtitleForHandoff(includingIPhoneExternalPGS: Bool,
                                                         carriedStepEmbeddedText: PlaybackEpisodeTrackIdentity? = nil)
        -> PlaybackEpisodeTrackSelection.Subtitle? {
        guard startedReporting, permitsEpisodeTracks, request.serverKind == .jellyfin,
              remoteSubtitleTarget != nil, let stream, let item = player.currentItem,
              selectedBurnedSubtitleID == nil else { return nil }
        mediaTracks.synchronizeSelection(for: item)
        let selection = recordedEpisodeTracks.subtitle ?? carriedStepEmbeddedText.map(PlaybackEpisodeTrackSelection.Subtitle.track)
        switch selection {
        case .off:
            return selectedExternalSubtitle == nil && selectedEmbeddedSubtitle == nil ? .off : nil
        case .track(let identity), .jellyfinExternalPGS(let identity):
            if let id = selectedExternalSubtitle {
                guard let supplied = stream.externalSubtitles.first(where: { $0.id == id }),
                      supplied == externalSubtitleTracks.first(where: { $0.id == id }),
                      supplied.episodeIdentity == identity else { return nil }
                if supplied.isExternalPGSSidecar {
                    #if os(iOS)
                    guard includingIPhoneExternalPGS, UIDevice.current.userInterfaceIdiom == .phone else { return nil }
                    #endif
                    guard stream.method == "DirectPlay", bitmapSubtitleCues != nil else { return nil }
                    return .jellyfinExternalPGS(identity)
                }
                guard case .track = recordedEpisodeTracks.subtitle, subtitleCues != nil else { return nil }
            } else {
                guard case .track = selection,
                      embeddedSubtitleTracks.first(where: { $0.id == selectedEmbeddedSubtitle })?.episodeIdentity == identity,
                      JellyfinSeriesPrimarySubtitleChoices.matchingEmbeddedTrack(identity, in: stream.information?.subtitles ?? []) != nil
                else { return nil }
            }
            return .track(identity)
        default:
            return nil
        }
    }

    private func activeJellyfinEmbeddedPGSTracks() -> PlaybackEpisodeTrackSelection? {
        guard startedReporting, permitsEpisodeTracks, request.isEpisode, request.serverKind == .jellyfin,
              !streamedJellyfinEmbeddedPGSTracks.isEmpty, let stream, let item = player.currentItem else { return nil }
        let identity: PlaybackEpisodeTrackIdentity?
        if let id = selectedStreamedJellyfinEmbeddedPGS, bitmapSubtitleCues != nil,
           let track = stream.information?.subtitles.first(where: { $0.id == id }) {
            let title = track.title ?? track.displayTitle
            let forced = track.isForced || PlaybackEpisodeTrackIdentity.namesForcedSubtitles(title)
            guard let matched = PlaybackEpisodeTrackIdentity(language: track.language, title: title, isForced: forced)
            else { return nil }
            identity = matched
        } else {
            mediaTracks.synchronizeSelection(for: item)
            let startup = request.trackSelection?.embeddedJellyfinPGS
            #if os(iOS)
            let explicitOff = recordedEpisodeTracks.subtitle == .jellyfinEmbeddedPGS(nil)
            #else
            let explicitOff = recordedEpisodeTracks.subtitle == .off
            #endif
            guard selectedExternalSubtitle == nil, selectedEmbeddedSubtitle == nil,
                  explicitOff || startup == .off || startup == .episode(nil) else { return nil }
            identity = nil
        }
        let plannedAudio: PlaybackEpisodeTrackIdentity?
        if let audio = stream.information?.negotiatedJellyfinAudio, audio.id == request.trackSelection?.audioIndex {
            plannedAudio = PlaybackEpisodeTrackIdentity(language: audio.language, title: audio.title ?? audio.displayTitle)
        } else {
            plannedAudio = nil
        }
        return PlaybackEpisodeTrackSelection(audio: episodeTrackSelection.audio ?? plannedAudio, subtitle: .jellyfinEmbeddedPGS(identity))
    }

    private func beginReporting(at time: Double) {
        let shouldReport = server != nil && stream != nil
        startedReporting = shouldReport
        if shouldReport { reportProgress(.start, at: time) }
    }

    private func playbackStarted(at time: Double) {
        updateAudiobookPlaybackState(at: time)
        canReportPosition = onPosition != nil
        if canReportPosition { reportPosition(time) }
        beginReporting(at: time)
    }

    private func updateAudiobookPlaybackState(at position: Double) {
        guard request.isAudio else { return }
        let duration = navigationDuration
        let rate = player.rate > 0 ? player.rate : player.defaultRate
        let state = AudiobookPlaybackState(position: min(position, duration ?? position), duration: duration,
                                           isPlaying: player.timeControlStatus != .paused, rate: Double(rate))
        if audiobookPlaybackState != state { audiobookPlaybackState = state }
    }

    private func reportPosition(_ seconds: Double) {
        guard let onPosition, let ticks = Int64(exactly: (seconds * 10_000_000).rounded()) else { return }
        lastPositionReport = Date()
        onPosition(max(0, ticks))
    }

    private var isPaused: Bool {
        #if MOONFIN_AETHER_COMPATIBILITY
        if let playback = compatibilityPlayback { return playback.paused }
        #endif
        return player.timeControlStatus == .paused
    }

    private func release(stream: PlaybackServer.Stream, from server: PlaybackServer, refusesLiveCloseRedirects: Bool = false) {
        let previous = reportTask
        reportTask = Task {
            _ = await previous?.value
            return await server.release(stream, refusesLiveCloseRedirects: refusesLiveCloseRedirects)
        }
    }

    private func reportProgress(_ event: PlaybackServer.PlaybackEvent = .progress, at time: Double? = nil,
                                confirmsPlexEncoderRelease: Bool = false, requiresAcceptedJellyfinStop: Bool = false,
                                refusesJellyfinStopRedirects: Bool = false,
                                releaseAfterStop: Bool = true, requiresAcceptedJellyfinEncoderRelease: Bool = false) {
        guard let server, let stream else { return }
        let position = time ?? currentMediaTime
        let paused = isPaused
        let muted = player.isMuted
        let gain = Int((player.volume * 100).rounded())
        let canSeek = !request.isLive || liveTVTimeShift != nil
        let previous = reportTask
        lastProgressReport = Date()
        lastReportedPause = paused
        let report = Task {
            _ = await previous?.value
            return await server.report(event, stream: stream, seconds: position, paused: paused, muted: muted,
                                       volume: gain, canSeek: canSeek, confirmsPlexEncoderRelease: confirmsPlexEncoderRelease,
                                       requiresAcceptedJellyfinStop: requiresAcceptedJellyfinStop,
                                       refusesJellyfinStopRedirects: refusesJellyfinStopRedirects, releaseAfterStop: releaseAfterStop,
                                       requiresAcceptedJellyfinEncoderRelease: requiresAcceptedJellyfinEncoderRelease)
        }
        reportTask = report
        #if os(tvOS)
        if let recordingReturn = request.recordingPlaybackReturn {
            if event == .start {
                recordingReturn.recordGrowingStop(nil, for: request)
            } else if event == .stop {
                recordingReturn.recordGrowingStop(report, for: request)
            }
        }
        #endif
    }

    private static func cmTime(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 1_000_000)
    }
}
