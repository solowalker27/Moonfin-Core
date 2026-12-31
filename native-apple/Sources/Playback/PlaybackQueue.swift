import Foundation

struct MusicSleepTimer {
    enum Option: Int, CaseIterable, Identifiable {
        case off = 0
        case minutes15 = 15
        case minutes30 = 30
        case minutes60 = 60
        case endOfTrack = -1

        var id: Self { self }

        var title: String {
            switch self {
            case .off: String(localized: "Off")
            case .endOfTrack: String(localized: "End of track")
            case .minutes15, .minutes30, .minutes60:
                Duration.seconds(rawValue * 60).formatted(.units(allowed: [.minutes], width: .abbreviated))
            }
        }
    }

    struct Arm: Equatable {
        enum Target: Equatable {
            case wallClock(ContinuousClock.Instant)
            case trackEnd(UUID)
        }

        let id = UUID()
        let option: Option
        let presentationID: UUID
        let target: Target

        var deadline: ContinuousClock.Instant? {
            guard case let .wallClock(instant) = target else { return nil }
            return instant
        }
    }

    private(set) var arm: Arm?

    mutating func select(_ option: Option, presentationID: UUID, playbackID: UUID, now: ContinuousClock.Instant) {
        switch option {
        case .off:
            cancel()
        case .endOfTrack:
            arm = Arm(option: option, presentationID: presentationID, target: .trackEnd(playbackID))
        case .minutes15, .minutes30, .minutes60:
            let due = now + .seconds(option.rawValue * 60)
            arm = Arm(option: option, presentationID: presentationID, target: .wallClock(due))
        }
    }

    mutating func expire(_ expected: Arm, presentationID: UUID, now: ContinuousClock.Instant) -> Bool {
        guard arm == expected, expected.presentationID == presentationID, let deadline = expected.deadline,
              now >= deadline else { return false }
        cancel()
        return true
    }

    mutating func didFinish(_ playbackID: UUID, presentationID: UUID, now: ContinuousClock.Instant) -> Bool {
        guard let arm, arm.presentationID == presentationID else { return false }
        switch arm.target {
        case let .trackEnd(expected) where expected == playbackID:
            cancel()
            return true
        case .wallClock:
            return expire(arm, presentationID: presentationID, now: now)
        default:
            return false
        }
    }

    mutating func playbackChanged(to playbackID: UUID) {
        guard let arm, case let .trackEnd(expected) = arm.target, expected != playbackID else { return }
        cancel()
    }

    mutating func cancel() {
        arm = nil
    }
}

struct PlaybackNextUpTimeout: RawRepresentable, Hashable, Identifiable {
    static let storageKey = "playback.nextUpTimeout"
    static let off = Self(seconds: 0)
    static let sevenSeconds = Self(seconds: 7)
    private static let supportedSeconds = 0...30
    static let allCases = supportedSeconds.map { Self(seconds: $0) }

    let rawValue: Int

    init?(rawValue: Int) {
        guard rawValue.isMultiple(of: 1_000), Self.supportedSeconds.contains(rawValue / 1_000) else { return nil }
        self.rawValue = rawValue
    }

    private init(seconds: Int) {
        rawValue = seconds * 1_000
    }

    var id: Int { rawValue }
    var seconds: Int { rawValue / 1_000 }

    var title: String {
        if self == .off { return String(localized: "Off") }
        return Duration.seconds(seconds).formatted(.units(allowed: [.seconds], width: .wide))
    }

    @MainActor
    func countDown(onStart: (ContinuousClock.Instant) -> Void = { _ in }, onTick: (Int) -> Void) async throws {
        guard seconds > 0 else { return }
        try Task.checkCancellation()
        let deadline = ContinuousClock.now + .seconds(seconds)
        onStart(deadline)
        for remaining in stride(from: seconds, through: 1, by: -1) {
            try Task.checkCancellation()
            onTick(remaining)
            try await Task.sleep(until: deadline - .seconds(remaining - 1), clock: .continuous)
        }
        try Task.checkCancellation()
    }
}

enum PlaybackNextUpWindow {
    case outside
    case credits
    case extended
    case minimal
}

enum PlaybackNextUpDisplay: String, CaseIterable, Identifiable {
    static let storageKey = "playback.nextUpDisplay"
    static let replaceCreditsStorageKey = "replace_skip_outro_with_next_up"

    case extended
    case minimal
    case disabled

    var id: Self { self }

    var title: String {
        switch self {
        case .extended: String(localized: "Extended")
        case .minimal: String(localized: "Minimal")
        case .disabled: String(localized: "Disabled")
        }
    }

    func includes(_ window: PlaybackNextUpWindow) -> Bool {
        switch self {
        case .extended: window != .outside
        case .minimal: window == .minimal || window == .credits
        case .disabled: false
        }
    }
}

struct PlexSplitNextUpChild: Hashable {
    enum Session: Hashable {
        case direct(UUID)
        case capped(UUID)
    }

    let rendition: PlexSplitEpisode
    let session: Session

    var isCapped: Bool {
        if case .capped = session { return true }
        return false
    }
}

struct PlaybackNextUpPreview {
    struct Position: Equatable {
        let window: PlaybackNextUpWindow
        let plexSplitChild: PlexSplitNextUpChild?
    }

    let window: PlaybackNextUpWindow
    let finish: @MainActor (PlaybackNextUpDisplay) -> Bool
    var togglePlayback: (() -> Void)? = nil
    var plexDirectFile: PlexDirectEpisodeFile? = nil
    var plexSplitChild: PlexSplitNextUpChild? = nil
}

struct PlaybackFinishReport {
    let stop: Task<Bool, Never>
    let plexFile: PlexDirectEpisodeFile?
    let plexTracks: PlaybackEpisodeTrackSelection?
    var plexSplitChild: PlexSplitNextUpChild? = nil
    var jellyfinPrimarySubtitle: PlaybackEpisodeTrackSelection.Subtitle? = nil
    var jellyfinEmbeddedTracks: PlaybackEpisodeTrackSelection? = nil
    var jellyfinHLSAudio: PlaybackEpisodeTrackIdentity? = nil
    var jellyfinHLSExternalSubRip: PlaybackEpisodeTrackIdentity? = nil
    var jellyfinDirectEpisodeText: (selection: PlaybackEpisodeTrackSelection, subtitle: JellyfinDirectEpisodeText)?
    var finishedExactJellyfinEpisodeForOriginal = false
    var finishedExactJellyfinMusicDirectPlay = false
    var finishedExactTVAlbumEncoder = false

    func tracks(matching file: PlexDirectEpisodeFile?) -> PlaybackEpisodeTrackSelection? {
        guard let file, file == plexFile else { return nil }
        return plexTracks
    }
}

struct PlaybackNextUpCountdown: Hashable {
    let offer: PlaybackQueue.NextUp
    let timeout: PlaybackNextUpTimeout
    let autoplay: Bool
    var plexSplitChild: PlexSplitNextUpChild? = nil
}

enum PlexEpisodeOriginal: Equatable {
    case file(PlexDirectEpisodeFile)
    case split(PlexSplitEpisode)

    init?(direct request: PlaybackRequest) {
        guard request.serverKind == .plex, request.isEpisode, !request.isAudio, !request.isLive,
              request.localURL == nil, request.maxStreamingBitrate == nil,
              request.trackSelection?.isExplicit != true else { return nil }
        switch (request.plexDirectEpisodeFile, request.plexSplitEpisode) {
        case (let file?, nil) where request.mediaSourceID == nil || request.mediaSourceID == file.sourceID:
            self = .file(file)
        case (nil, let split?) where split.supportsNativeTracks
            && (request.mediaSourceID == nil || request.mediaSourceID == split.sourceID):
            self = .split(split)
        default:
            return nil
        }
    }

    var sourceID: String {
        switch self {
        case .file(let file): file.sourceID
        case .split(let split): split.sourceID
        }
    }
}

struct PlaybackQueue {
    struct NextUp: Hashable {
        let playbackID: UUID
        let itemID: String
        let occurrenceID: UUID?

        init(playbackID: UUID, itemID: String, occurrenceID: UUID? = nil) {
            self.playbackID = playbackID
            self.itemID = itemID
            self.occurrenceID = occurrenceID
        }
    }

    enum AlbumRepeatMode {
        case off, all, one

        var next: Self {
            switch self {
            case .off: .all
            case .all: .one
            case .one: .off
            }
        }
    }

    enum AdjacentDirection: Hashable {
        case previous, next
    }

    private struct Entry {
        let id = UUID()
        var request: PlaybackRequest
    }

    private var items: [Entry]
    private var position = 0
    private(set) var playbackID = UUID()
    private var isFinished = false
    private var nextUpDismissed = false
    #if os(tvOS)
    private var originalAlbumOrder: [UUID]?
    #endif
    private var plexEpisodePlayback: (file: PlexDirectEpisodeFile, tracks: PlaybackEpisodeTrackSelection?)?
    private var plexCappedSplitEpisode: PlexSplitEpisode?
    private var plexDirectSplitEpisode: PlexSplitEpisode?
    #if os(iOS)
    private var currentDownloadedOriginal: PlaybackRequest?
    #endif

    init(request: PlaybackRequest, prerolls: [PlaybackRequest] = [], preceding: [PlaybackRequest] = []) {
        items = (preceding + prerolls + [request]).map(Entry.init(request:))
        position = preceding.count
    }

    @discardableResult
    mutating func replaceSeason(with requests: [PlaybackRequest], startingAt index: Int,
                                requiringCappedPlexFile file: PlexDirectEpisodeFile? = nil,
                                requiringCappedPlexSplit split: PlexSplitEpisode? = nil,
                                requiringDirectPlexOriginal directOriginal: PlexEpisodeOriginal? = nil,
                                carryingPlexTracks tracks: PlaybackEpisodeTrackSelection? = nil) -> Bool {
        guard requests.indices.contains(index),
              file == nil || (requests[index].plexDirectEpisodeFile == file && (requests[index].maxStreamingBitrate ?? 0) > 0),
              split == nil || (file == nil && requests[index].plexSplitEpisode == split && (requests[index].maxStreamingBitrate ?? 0) > 0)
        else { return false }
        if let directOriginal {
            guard file == nil, split == nil, PlexEpisodeOriginal(direct: requests[index]) == directOriginal else { return false }
        }
        items = requests.map(Entry.init(request:))
        #if os(tvOS)
        originalAlbumOrder = nil
        #endif
        #if os(iOS)
        currentDownloadedOriginal = nil
        #endif
        position = index
        playbackID = UUID()
        isFinished = false
        nextUpDismissed = false
        let subtitle: PlaybackEpisodeTrackSelection.Subtitle? = switch tracks?.subtitle {
        case .off: .off
        case .track(let identity) where !identity.isForced: .track(identity)
        case .plexEmbedded(let identity) where !identity.isForced: .plexEmbedded(identity)
        default: nil
        }
        plexEpisodePlayback = file.map { ($0, PlaybackEpisodeTrackSelection(audio: tracks?.audio, subtitle: subtitle)) }
        plexCappedSplitEpisode = split
        plexDirectSplitEpisode = nil
        switch directOriginal {
        case .file(let original): plexEpisodePlayback = (original, nil)
        case .split(let original): plexDirectSplitEpisode = original
        case nil: break
        }
        return true
    }

    var current: PlaybackRequest {
        #if os(iOS)
        if let currentDownloadedOriginal { return currentDownloadedOriginal }
        #endif
        var request = items[position].request
        request.requiredPlexNextUpFile = plexEpisodePlayback?.file
        request.requiredPlexCappedSplitEpisode = plexCappedSplitEpisode
        request.requiredPlexDirectSplitEpisode = plexDirectSplitEpisode
        request.requiredPlexNextUpAudio = request.maxStreamingBitrate != nil ? plexEpisodePlayback?.tracks?.audio : nil
        request.requiredPlexNextUpSubtitleOff = request.maxStreamingBitrate != nil && plexEpisodePlayback?.tracks?.subtitle == .off
        if request.maxStreamingBitrate != nil, case let .track(identity) = plexEpisodePlayback?.tracks?.subtitle, !identity.isForced {
            request.requiredPlexNextUpSidecar = identity
        } else {
            request.requiredPlexNextUpSidecar = nil
        }
        if request.maxStreamingBitrate != nil, case let .plexEmbedded(identity) = plexEpisodePlayback?.tracks?.subtitle, !identity.isForced {
            request.requiredPlexNextUpEmbedded = identity
        } else {
            request.requiredPlexNextUpEmbedded = nil
        }
        return request
    }

    var plexNextUpTracks: PlaybackEpisodeTrackSelection? {
        items[position].request.maxStreamingBitrate == nil ? plexEpisodePlayback?.tracks : nil
    }

    var preceding: [PlaybackRequest] { items.prefix(position).map(\.request) }
    var previous: PlaybackRequest? { position > 0 ? items[position - 1].request : nil }
    var upcoming: [PlaybackRequest] { upcomingEntries.map(\.request) }
    func adjacentOccurrence(_ direction: AdjacentDirection) -> (id: UUID, request: PlaybackRequest)? {
        let index = direction == .next ? position + 1 : position - 1
        guard items.indices.contains(index) else { return nil }
        let entry = items[index]
        return (entry.id, entry.request)
    }

    private var upcomingEntries: ArraySlice<Entry> { items.dropFirst(position + 1) }

    var didFinishCurrent: Bool { isFinished }

    var nextUp: NextUp? { isFinished ? nextOffer : nil }

    var nextUpPreview: NextUp? {
        guard let next = upcomingEntries.first?.request, next.id != current.id,
              !current.isAudio, !current.isLive, current.cinemaPreroll == nil,
              !next.isAudio, !next.isLive, next.runtimeTicks.map({ $0 > 0 }) != false else { return nil }
        return nextOffer
    }

    func startsNextUpCountdownInPreview(verifiedPlexFile: PlexDirectEpisodeFile? = nil,
                                        verifiedPlexSplitChild: PlexSplitNextUpChild? = nil) -> Bool {
        guard let next = upcomingEntries.first?.request else { return false }
        if current.supportsTimedNextUpPreview, next.supportsTimedNextUpPreview {
            return current.serverKind == next.serverKind && current.serverURL == next.serverURL
                && current.userID == next.userID && current.accountID == next.accountID
        }
        if let mixed = mixedPlexNextUpTarget {
            return matchesMixedPlexNextUpSource(for: mixed, file: verifiedPlexFile, child: verifiedPlexSplitChild)
        }
        if requiresSplitNextUpProof {
            return splitNextUpTarget != nil && matchesSplitNextUpChild(verifiedPlexSplitChild)
        }
        return matchingPlexNextUpFile(verifiedPlexFile: verifiedPlexFile) != nil
    }

    func matchingPlexNextUpFile(verifiedPlexFile: PlexDirectEpisodeFile?) -> PlexDirectEpisodeFile? {
        #if os(iOS)
        let current = self.current
        guard let verifiedPlexFile, let next = plexNextUpCandidate,
              current.mediaSourceID == nil || current.mediaSourceID == verifiedPlexFile.sourceID,
              let successor = next.plexDirectEpisodeFile,
              next.mediaSourceID == nil || next.mediaSourceID == successor.sourceID else { return nil }
        return successor
        #else
        return nil
        #endif
    }

    var requiresSplitNextUpProof: Bool {
        #if os(iOS)
        let current = self.current
        guard current.serverKind == .plex, let split = current.plexSplitEpisode else { return false }
        if let cap = current.maxStreamingBitrate { return cap > 0 }
        return current.isEpisode && current.localURL == nil && current.trackSelection?.isExplicit != true
            && split.supportsNativeTracks
        #else
        return false
        #endif
    }

    var splitNextUpTarget: PlexSplitEpisode? {
        guard requiresSplitNextUpProof, let currentSplit = current.plexSplitEpisode,
              current.mediaSourceID == nil || current.mediaSourceID == currentSplit.sourceID,
              let next = plexNextUpCandidate, let split = next.plexSplitEpisode, split.sourceID != currentSplit.sourceID,
              next.maxStreamingBitrate != nil || split.supportsNativeTracks,
              next.mediaSourceID == nil || next.mediaSourceID == split.sourceID else { return nil }
        return split
    }

    func matchesSplitNextUpChild(_ child: PlexSplitNextUpChild?) -> Bool {
        guard requiresSplitNextUpProof, let child, child.rendition == current.plexSplitEpisode,
              child.isCapped == (current.maxStreamingBitrate != nil) else { return false }
        return current.mediaSourceID == nil || current.mediaSourceID == child.rendition.sourceID
    }

    var mixedPlexNextUpTarget: PlexEpisodeOriginal? {
        #if os(iOS)
        let current = self.current
        guard let next = plexNextUpCandidate, current.trackSelection?.isExplicit != true else { return nil }
        let capped = current.maxStreamingBitrate != nil
        if let old = current.plexDirectEpisodeFile, let split = next.plexSplitEpisode,
           current.plexSplitEpisode == nil, next.plexDirectEpisodeFile == nil,
           old.sourceID != split.sourceID, capped || split.supportsNativeTracks,
           current.mediaSourceID == nil || current.mediaSourceID == old.sourceID,
           next.mediaSourceID == nil || next.mediaSourceID == split.sourceID {
            return .split(split)
        }
        if let old = current.plexSplitEpisode, let file = next.plexDirectEpisodeFile,
           current.plexDirectEpisodeFile == nil, next.plexSplitEpisode == nil,
           old.sourceID != file.sourceID, capped || old.supportsNativeTracks,
           current.mediaSourceID == nil || current.mediaSourceID == old.sourceID,
           next.mediaSourceID == nil || next.mediaSourceID == file.sourceID {
            return .file(file)
        }
        #endif
        return nil
    }

    private func matchesMixedPlexNextUpSource(for target: PlexEpisodeOriginal,
                                             file: PlexDirectEpisodeFile?, child: PlexSplitNextUpChild?) -> Bool {
        switch target {
        case .file: matchesSplitNextUpChild(child)
        case .split: file != nil && file == current.plexDirectEpisodeFile
        }
    }

    func hasRequiredPlexNextUpSource(file: PlexDirectEpisodeFile?, child: PlexSplitNextUpChild?) -> Bool {
        if let mixed = mixedPlexNextUpTarget {
            return matchesMixedPlexNextUpSource(for: mixed, file: file, child: child)
        }
        return !requiresSplitNextUpProof || matchesSplitNextUpChild(child)
    }

    private var plexNextUpCandidate: PlaybackRequest? {
        let current = self.current
        guard nextUpPreview != nil, let next = upcomingEntries.first?.request,
              current.serverKind == .plex, next.serverKind == .plex, current.isEpisode, next.isEpisode,
              current.localURL == nil, next.localURL == nil, current.serverURL != nil, current.serverURL == next.serverURL,
              let account = current.accountID, !account.isEmpty, account == next.accountID,
              let device = current.deviceID, !device.isEmpty, device == next.deviceID,
              !current.userID.isEmpty, current.userID == next.userID,
              !current.accessToken.isEmpty, current.accessToken == next.accessToken, current.authorization == next.authorization,
              let series = current.episodeContext?.seriesID, !series.isEmpty, series == next.episodeContext?.seriesID,
              current.maxStreamingBitrate == next.maxStreamingBitrate, current.maxStreamingBitrate.map({ $0 > 0 }) != false,
              next.trackSelection?.isExplicit != true else { return nil }
        return next
    }

    func timedNextUp(preview: NextUp?, timeout: PlaybackNextUpTimeout, autoplay: Bool,
                     verifiedPlexFile: PlexDirectEpisodeFile? = nil,
                     verifiedPlexSplitChild: PlexSplitNextUpChild? = nil) -> PlaybackNextUpCountdown? {
        guard timeout != .off, let offer = nextUpPreview else { return nil }
        let startsInPreview = startsNextUpCountdownInPreview(verifiedPlexFile: verifiedPlexFile,
                                                            verifiedPlexSplitChild: verifiedPlexSplitChild)
        guard (nextUp == offer || (startsInPreview && preview == offer)),
              startsInPreview || (!requiresSplitNextUpProof && mixedPlexNextUpTarget == nil) else { return nil }
        return PlaybackNextUpCountdown(offer: offer, timeout: timeout, autoplay: autoplay,
                                       plexSplitChild: requiresSplitNextUpProof ? verifiedPlexSplitChild : nil)
    }

    private var nextOffer: NextUp? {
        guard !nextUpDismissed, let candidate = upcomingEntries.first else { return nil }
        return NextUp(playbackID: playbackID, itemID: candidate.request.itemID, occurrenceID: candidate.id)
    }

    mutating func append(_ requests: [PlaybackRequest], allowRepeats: Bool = false) {
        if allowRepeats {
            items.append(contentsOf: requests.map(Entry.init(request:)))
            return
        }
        var known = Set(items.map { $0.request.id })
        let additional = requests.filter { known.insert($0.id).inserted }
        items.append(contentsOf: additional.map(Entry.init(request:)))
    }

    @discardableResult
    mutating func finish(playbackID: UUID) -> Bool {
        guard self.playbackID == playbackID, !isFinished else { return false }
        isFinished = true
        return true
    }

    #if os(tvOS)
    var canShuffleAlbum: Bool { items.count > 1 && !isFinished }
    var isAlbumShuffled: Bool { originalAlbumOrder != nil }

    mutating func setAlbumShuffle(_ enabled: Bool) {
        guard canShuffleAlbum, enabled != isAlbumShuffled else { return }
        let current = items[position]
        if enabled {
            originalAlbumOrder = items.map(\.id)
            var remaining = items
            remaining.remove(at: position)
            items = [current] + remaining.shuffled()
            position = 0
        } else if let originalAlbumOrder {
            let entriesByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            let originalIDs = Set(originalAlbumOrder)
            // Radio may have appended new occurrences while Shuffle was enabled.
            let restored = originalAlbumOrder.compactMap { entriesByID[$0] }
                + items.filter { !originalIDs.contains($0.id) }
            guard let currentPosition = restored.firstIndex(where: { $0.id == current.id }) else { return }
            items = restored
            position = currentPosition
            self.originalAlbumOrder = nil
        }
    }
    #endif

    #if os(iOS) || os(tvOS)
    enum AlbumManualStep {
        case restart, finish, occurrence(UUID)
    }

    func albumManualStep(_ direction: AdjacentDirection, mode: AlbumRepeatMode, elapsed: Double) -> AlbumManualStep {
        switch direction {
        case .previous:
            if elapsed >= 4 { return .restart }
            if position > 0 { return .occurrence(items[position - 1].id) }
            return mode == .all ? .occurrence(items[items.count - 1].id) : .restart
        case .next:
            if items.indices.contains(position + 1) {
                return .occurrence(items[mode == .one ? position : position + 1].id)
            }
            return mode == .all ? .occurrence(items[0].id) : .finish
        }
    }

    mutating func playAlbumOccurrence(_ id: UUID) -> Bool {
        guard !isFinished, let index = items.firstIndex(where: { $0.id == id }) else { return false }
        position = index
        restartCurrent()
        return true
    }

    #endif

    #if os(iOS) || os(tvOS)
    func albumRepeatOccurrence(_ mode: AlbumRepeatMode) -> UUID? {
        albumRepeatIndex(mode).map { items[$0].id }
    }

    mutating func playAlbumRepeat(_ mode: AlbumRepeatMode, matching id: UUID) {
        guard isFinished, let index = albumRepeatIndex(mode), items[index].id == id else { return }
        position = index
        restartCurrent()
    }

    private func albumRepeatIndex(_ mode: AlbumRepeatMode) -> Int? {
        switch mode {
        case .off: nil
        case .all: items.indices.contains(position + 1) ? position + 1 : items.startIndex
        case .one: position
        }
    }
    #endif

    @discardableResult
    mutating func advanceCinemaPreroll(playbackID: UUID) -> Bool {
        guard self.playbackID == playbackID, current.cinemaPreroll != nil else { return false }
        return playUpcoming(at: 0)
    }

    mutating func dismissNextUp() {
        nextUpDismissed = true
    }

    @discardableResult
    mutating func advance(_ prompt: NextUp, requiring file: PlexDirectEpisodeFile? = nil,
                          requiringPlexSplit split: PlexSplitEpisode? = nil,
                          carryingPlexTracks tracks: PlaybackEpisodeTrackSelection? = nil,
                          applyingJellyfinTracks jellyfinTracks: PlaybackTrackSelection? = nil) -> Bool {
        guard nextUp == prompt, mixedPlexNextUpTarget == nil,
              file == nil || upcomingEntries.first?.request.plexDirectEpisodeFile == file,
              split == nil || (file == nil && splitNextUpTarget == split),
              playUpcoming(at: 0) else { return false }
        if let jellyfinTracks {
            items[position].request.mediaSourceID = jellyfinTracks.sourceID
            items[position].request.trackSelection = jellyfinTracks
        }
        plexEpisodePlayback = file.map { ($0, tracks) }
        if current.maxStreamingBitrate == nil {
            plexDirectSplitEpisode = split
        } else {
            plexCappedSplitEpisode = split
        }
        return true
    }

    @discardableResult
    mutating func advance(_ prompt: NextUp, requiringMixedPlexTarget target: PlexEpisodeOriginal) -> Bool {
        guard nextUp == prompt, mixedPlexNextUpTarget == target, playUpcoming(at: 0) else { return false }
        switch target {
        case .file(let file): plexEpisodePlayback = (file, nil)
        case .split(let split):
            if current.maxStreamingBitrate == nil {
                plexDirectSplitEpisode = split
            } else {
                plexCappedSplitEpisode = split
            }
        }
        return true
    }

    var downloadedEpisodeNavigationRequest: PlaybackRequest? {
        #if os(iOS)
        if currentDownloadedOriginal != nil { return items[position].request }
        #endif
        return nil
    }

    #if os(iOS)
    mutating func useDownloadedEpisode(_ original: PlaybackRequest) {
        let target = items[position].request
        guard target.isEpisode, target.serverKind == .jellyfin, original.isEpisode,
              original.itemID == target.itemID, original.accountID == target.accountID,
              original.mediaSourceID?.caseInsensitiveCompare(target.mediaSourceID ?? target.itemID) == .orderedSame,
              original.serverURL == nil, original.localURL != nil, original.resumeTicks == target.resumeTicks else { return }
        currentDownloadedOriginal = original
    }

    mutating func advance(_ prompt: NextUp, usingDownloadedOriginal original: PlaybackRequest) -> Bool {
        guard nextUp == prompt, let successor = upcomingEntries.first?.request,
              original.itemID == successor.itemID, original.accountID == successor.accountID,
              original.serverURL == nil, original.localURL != nil, original.resumeTicks == 0,
              advance(prompt) else { return false }
        currentDownloadedOriginal = original
        return true
    }
    #endif

    @discardableResult
    mutating func playUpcoming(at offset: Int) -> Bool {
        guard offset >= 0, offset < upcomingEntries.count else { return false }
        position += 1 + offset
        restartCurrent()
        return true
    }

    mutating func playAdjacentOccurrence(_ direction: AdjacentDirection, matching id: UUID) -> Bool {
        guard adjacentOccurrence(direction)?.id == id else { return false }
        return direction == .next ? playUpcoming(at: 0) : playPrevious()
    }

    @discardableResult
    mutating func playPrevious() -> Bool {
        guard position > 0 else { return false }
        position -= 1
        restartCurrent()
        return true
    }

    mutating func restartCurrent() {
        #if os(iOS)
        currentDownloadedOriginal = nil
        #endif
        items[position].request.resumeTicks = 0
        playbackID = UUID()
        isFinished = false
        nextUpDismissed = false
        plexEpisodePlayback = nil
        plexCappedSplitEpisode = nil
        plexDirectSplitEpisode = nil
    }

    mutating func removeUpcoming(at offsets: IndexSet) {
        let upcomingCount = upcomingEntries.count
        for offset in offsets.reversed() where offset < upcomingCount {
            items.remove(at: position + 1 + offset)
        }
    }

    mutating func moveUpcoming(from offsets: IndexSet, to destination: Int) {
        guard !offsets.isEmpty, let last = offsets.last,
              last < upcoming.count, (0...upcoming.count).contains(destination) else { return }
        let firstUpcomingIndex = position + 1
        let moved = offsets.map { items[firstUpcomingIndex + $0] }
        removeUpcoming(at: offsets)
        let adjustedDestination = destination - offsets.count(in: 0..<destination)
        items.insert(contentsOf: moved, at: firstUpcomingIndex + adjustedDestination)
    }
}

enum EpisodeQueuePlanner {
    static func successors(after current: MediaItem, in season: [MediaItem], now: Date = .now) -> [MediaItem]? {
        guard let seriesID = current.seriesID else { return nil }
        let episodes = ordered(season.filter { $0.type == "Episode" && $0.seriesID == seriesID })
        guard let position = episodes.firstIndex(where: { $0.id == current.id }) else { return nil }
        return episodes.dropFirst(position + 1).filter { isEligible($0, now: now) }
    }

    static func nextSeason(after number: Int, in seasons: [MediaItem]) -> MediaItem? {
        seasons
            .filter { $0.type == "Season" && ($0.indexNumber ?? 0) > number }
            .min { ($0.indexNumber ?? 0, $0.id) < ($1.indexNumber ?? 0, $1.id) }
    }

    static func ordered(_ episodes: [MediaItem]) -> [MediaItem] {
        if episodes.contains(where: { $0.parentIndexNumber == 0 }),
           episodes.contains(where: { $0.parentIndexNumber != 0 }) {
            // The server already inserted each special at its air-order position.
            return episodes
        }
        return episodes.sorted {
            ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0, $0.id) <
            ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0, $1.id)
        }
    }

    static func isEligible(_ item: MediaItem, now: Date = .now) -> Bool {
        item.type == "Episode" && hasAvailableMedia(item, now: now)
    }

    static func hasAvailableMedia(_ item: MediaItem, now: Date = .now) -> Bool {
        guard item.locationType?.lowercased() != "virtual",
              item.isVirtualItem != true, item.isMissing != true, item.isPlaceholder != true else { return false }
        if let premiere = item.premiereDate.flatMap(serverDate), premiere > now.addingTimeInterval(300) {
            return false
        }
        if item.mediaSources?.isEmpty == true { return false }
        if let runtime = item.runtimeTicks { return runtime > 0 }
        let sourceRuntimes = item.mediaSources?.compactMap(\.runtimeTicks) ?? []
        return sourceRuntimes.isEmpty || sourceRuntimes.contains { $0 > 0 }
    }

    private static func serverDate(_ value: String) -> Date? {
        let timestamp = value.count == 10 ? value + "T00:00:00Z" : value
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)
    }
}
