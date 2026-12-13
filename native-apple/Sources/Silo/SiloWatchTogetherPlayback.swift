import AVKit
import SwiftUI

@MainActor @Observable
final class SiloWatchTogetherPlayback: Identifiable {
    struct Epoch: Equatable {
        let roomID: UUID
        let revision: Int
        let contentID: String
        let fileID: String

        init?(_ room: SiloWatchTogetherRoom) {
            guard room.phase == .playing, let selection = room.selection,
                  let file = selection.fileID, !file.isEmpty else { return nil }
            roomID = room.id
            revision = room.selectionRevision
            contentID = selection.contentID
            fileID = file
        }
    }

    nonisolated let id: UUID
    let epoch: Epoch
    private(set) var player = AVPlayer()
    private(set) var title = String(localized: "Watch Together")
    private(set) var status = String(localized: "Preparing Room Playback")
    private(set) var failure: String?
    private(set) var transportFailure: String?
    private(set) var selectedSubtitle: SiloSubtitleTrack?
    private(set) var subtitleFailure: String?

    @ObservationIgnored private let client: SiloWatchTogetherClient
    @ObservationIgnored private let send: @MainActor (SiloRoomPlaybackFrame) async throws -> Void
    private var room: SiloWatchTogetherRoom
    @ObservationIgnored private var opening: Task<Bool, Never>?
    @ObservationIgnored private var teardown: Task<Bool, Never>?
    @ObservationIgnored private var commanding: Task<Void, Never>?
    @ObservationIgnored private var reporting: Task<Void, Never>?
    @ObservationIgnored private var session: SiloPlaybackSession?
    private var displayedPlan: SiloPlaybackPlan?
    private var failedSeekCommand: String?
    @ObservationIgnored private var candidatePlayer: AVPlayer?
    @ObservationIgnored private var reanchoring: (id: UUID, task: Task<SiloPlaybackPlan, Error>)?
    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var requestedCommand: String?
    @ObservationIgnored private var reattachment: Task<Void, Never>?
    private var recovery: Recovery?
    private var subtitleChoice = SubtitleChoice.automatic
    private var subtitleCues: PlaybackSubtitleCues?
    @ObservationIgnored private var subtitleOperation: Task<Void, Never>?
    private var applied: SiloRoomTransportCommand?
    private var pendingTransport: PendingTransport?
    private var initialResume: InitialResume?
    @ObservationIgnored private var requesting: Task<Void, Never>?
    @ObservationIgnored private var lastReport = Date.distantPast
    @ObservationIgnored private var lastSessionReport = Date.distantPast
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private nonisolated(unsafe) var endObserver: NSObjectProtocol?
    private var preservesEndNotification = false
    private(set) var reachedEpisodeEnd = false

    private enum SubtitleChoice {
        case automatic
        case off
        case track(SiloSubtitleTrack)
    }

    private enum Recovery {
        case suspended
        case awaitingTransport
    }

    private enum InitialResume: Equatable {
        case awaitingSource(Double)
        case awaitingSeek(Double)
        case failed
    }

    private struct PendingTransport {
        let id = UUID()
        let action: SiloRoomTransportCommand.Action
        let resumesRoom: Bool
    }

    init(id: UUID, epoch: Epoch, room: SiloWatchTogetherRoom, client: SiloWatchTogetherClient,
         initialResume: Double? = nil, send: @escaping @MainActor (SiloRoomPlaybackFrame) async throws -> Void) {
        self.id = id
        self.epoch = epoch
        self.room = room
        self.client = client
        self.send = send
        self.initialResume = initialResume.map { .awaitingSource($0) }
    }

    deinit {
        opening?.cancel()
        commanding?.cancel()
        reporting?.cancel()
        requesting?.cancel()
        reattachment?.cancel()
        subtitleOperation?.cancel()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let session {
            Task { try? await session.stop(playerSeconds: nil) }
        }
    }

    func begin() {
        guard opening == nil, !stopped else { return }
        let initial = room.anchorPosition ?? 0
        opening = Task { [weak self, client, epoch] in
            do {
                let title = try await client.silo.detail(id: epoch.contentID, fresh: true, forProfile: client.profile)
                guard title.id.utf8.elementsEqual(epoch.contentID.utf8), [.movie, .episode].contains(title.kind),
                      self?.stopped == false, !Task.isCancelled else { throw CancellationError() }
                let lease = try await client.silo.startPlayback(title, startSeconds: initial, selectedFileID: epoch.fileID,
                                                               forProfile: client.profile, watchTogether: true)
                guard let self, !self.stopped, !Task.isCancelled else {
                    return await Self.release(lease)
                }
                self.session = lease
                let id = try await lease.roomAttachmentID(forProfile: client.profile)
                guard !self.stopped, !Task.isCancelled else { return true }
                self.sessionID = id
                self.displayedPlan = lease.plan
                self.title = title.title
                let item = AVPlayerItem(url: lease.plan.url)
                self.player.replaceCurrentItem(with: item)
                self.observeEnd(of: item, plan: lease.plan)
                self.applySubtitlePlan(lease.plan)
                self.status = String(localized: "Waiting for Room")
                try await self.send(.attach(id))
                self.beginReports()
            } catch is CancellationError {
                self?.stop()
            } catch {
                self?.fail(error)
            }
            return true
        }
    }

    func update(_ snapshot: SiloWatchTogetherRoom) {
        guard !stopped, Epoch(snapshot) == epoch else { return }
        room = snapshot
    }

    var isRecoveringConnection: Bool { recovery != nil }

    func suspendForReconnect() -> String? {
        guard !stopped, failure == nil, player.currentItem != nil, session != nil,
              let sessionID, reanchoring == nil, recovery != nil || applied?.playbackState == .playing || applied?.playbackState == .paused,
              room.attachedSessionID == sessionID || (recovery != nil && room.attachedSessionID == nil) else { return nil }
        recovery = .suspended
        status = String(localized: "Reconnecting…")
        reattachment?.cancel()
        reattachment = nil
        commanding?.cancel()
        reporting?.cancel()
        reporting = nil
        clearTransportRequest()
        discardCandidatePlayer()
        player.cancelPendingPrerolls()
        player.pause()
        reachedEpisodeEnd = false
        applied = nil
        requestedCommand = nil
        return sessionID
    }

    func reattachAfterReconnect(_ snapshot: SiloWatchTogetherRoom, sessionID expected: String) -> Bool {
        guard recovery == .suspended, !stopped, Epoch(snapshot) == epoch,
              let session, sessionID == expected, snapshot.attachedSessionID == nil || snapshot.attachedSessionID == expected else { return false }
        room = snapshot
        recovery = .awaitingTransport
        reattachment = Task { [weak self, client] in
            do {
                let authorized = try await session.roomAttachmentID(forProfile: client.profile)
                guard let self, authorized == expected, await client.isCurrent(), !Task.isCancelled,
                      self.recovery == .awaitingTransport else { return }
                try await self.send(.attach(authorized))
            } catch {
                guard !Task.isCancelled, let self, self.recovery == .awaitingTransport else { return }
                self.recovery = .suspended
            }
        }
        return true
    }

    var subtitleTracks: [SiloSubtitleTrack] {
        guard !stopped, let plan = displayedPlan else { return [] }
        if let sidecar = plan.embeddedSubtitles.sidecar, !plan.subtitles.contains(where: { $0.id == sidecar.id }) {
            return plan.subtitles + [sidecar]
        }
        return plan.subtitles
    }

    var captionText: String? {
        guard !stopped, recovery == nil, let displayedPlan, let subtitleCues,
              player.currentItem?.status == .readyToPlay else { return nil }
        return displayedPlan.subtitleText(subtitleCues, playerSeconds: player.currentTime().seconds, delayMilliseconds: 0)
    }

    func chooseSubtitle(_ track: SiloSubtitleTrack?) {
        guard !stopped, let plan = displayedPlan, track.map({ subtitleTracks.contains($0) }) ?? true else { return }
        subtitleChoice = track.map(SubtitleChoice.track) ?? .off
        loadPersonalSubtitle(track, for: plan)
    }

    private func applySubtitlePlan(_ plan: SiloPlaybackPlan) {
        let track: SiloSubtitleTrack?
        switch subtitleChoice {
        case .automatic:
            track = plan.embeddedSubtitles.sidecar ?? plan.subtitles.first { $0.id == plan.selectedSubtitleID }
        case .off:
            track = nil
        case .track(let previous):
            let matching = subtitleTracks.filter { $0.matches(previous) }
            track = matching.count == 1 ? matching.first : nil
        }
        loadPersonalSubtitle(track, for: plan)
    }

    private func loadPersonalSubtitle(_ track: SiloSubtitleTrack?, for plan: SiloPlaybackPlan) {
        clearPersonalSubtitle()
        guard let track, let session else { return }
        selectedSubtitle = track
        subtitleOperation = Task { [weak self, client] in
            do {
                guard await client.isCurrent(), !Task.isCancelled else { return }
                let text = try await session.loadSubtitle(track, for: plan)
                guard await client.isCurrent(), !Task.isCancelled, let self, !self.stopped,
                      self.displayedPlan?.subtitleRevision == plan.subtitleRevision, self.selectedSubtitle == track else { return }
                self.subtitleCues = text
                self.subtitleOperation = nil
            } catch is CancellationError {
            } catch {
                guard await client.isCurrent(), !Task.isCancelled, let self, !self.stopped,
                      self.displayedPlan?.subtitleRevision == plan.subtitleRevision, self.selectedSubtitle == track else { return }
                self.selectedSubtitle = nil
                self.subtitleFailure = String(localized: "Couldn’t Load Subtitles")
                self.subtitleOperation = nil
            }
        }
    }

    private func clearPersonalSubtitle() {
        subtitleOperation?.cancel()
        subtitleOperation = nil
        selectedSubtitle = nil
        subtitleCues = nil
        subtitleFailure = nil
    }

    var isPlaying: Bool { applied?.playbackState == .playing }
    var isRequestingTransport: Bool { pendingTransport != nil }
    var showsTransport: Bool { room.canControlTransport == true }
    var transportToggle: SiloRoomTransportCommand.Action { room.playback == .playing ? .pause : .play }

    var sourcePosition: Double? {
        guard let displayedPlan else { return nil }
        let elapsed = player.currentTime().seconds
        return elapsed.isFinite ? displayedPlan.sourcePosition(elapsed) : nil
    }

    var sourceSeekRange: ClosedRange<Double>? {
        guard room.role == .host, showsTransport, let displayedPlan, let item = player.currentItem,
              item.status == .readyToPlay else { return nil }
        if let duration = displayedPlan.roomReanchorDuration, duration > 1.0 / 600 {
            return 0...(duration - 1.0 / 600)
        }
        let ranges: [ClosedRange<Double>] = item.seekableTimeRanges.compactMap { value in
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = range.end.seconds
            guard start.isFinite, end.isFinite, start < end else { return nil }
            return start...end
        }
        guard let timeline = displayedPlan.videoTimeline(playerSeconds: player.currentTime().seconds,
                                                        playerDuration: item.duration.seconds,
                                                        seekableRanges: ranges, rate: Double(player.rate)) else { return nil }
        let end = min(timeline.seekRange.upperBound, timeline.duration - 1.0 / 600)
        guard end > timeline.seekRange.lowerBound else { return nil }
        return timeline.seekRange.lowerBound...end
    }

    func allowsTransport(_ action: SiloRoomTransportCommand.Action) -> Bool {
        recovery == nil && pendingTransport == nil && (initialResume == nil || initialResume == .failed) && authorizesTransport(action)
    }

    func maySendTransport(_ action: SiloRoomTransportCommand.Action, at position: Double) -> Bool {
        guard let pendingTransport, pendingTransport.action == action else { return false }
        if pendingTransport.resumesRoom { return authorizesInitialResume(at: position) }
        return authorizesTransport(action) && (action != .seek || sourceSeekRange?.contains(position) == true)
    }

    func requestTransport(_ action: SiloRoomTransportCommand.Action, to target: Double? = nil) {
        guard allowsTransport(action) else { return }
        let position: Double?
        switch action {
        case .play: position = room.anchorPosition ?? sourcePosition
        case .pause: position = sourcePosition
        case .seek:
            guard let target, let sourceSeekRange, sourceSeekRange.contains(target) else { return }
            position = target
        }
        guard let position, position.isFinite, position >= 0 else { return }
        sendTransport(action, to: position, wasPaused: room.playback == .paused, resumesRoom: false)
    }

    private func sendTransport(_ action: SiloRoomTransportCommand.Action, to position: Double, wasPaused: Bool, resumesRoom: Bool) {
        let request = PendingTransport(action: action, resumesRoom: resumesRoom)
        transportFailure = nil
        pendingTransport = request
        requesting = Task { [weak self] in
            do {
                guard let self, await self.client.isCurrent(), !Task.isCancelled,
                      self.pendingTransport?.id == request.id, self.maySendTransport(action, at: position) else {
                    throw CancellationError()
                }
                try await self.send(.transport(action, position: position, paused: wasPaused))
                try await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, self.pendingTransport?.id == request.id else { return }
                self.rejectTransport()
            } catch is CancellationError {
                if self?.pendingTransport?.id == request.id {
                    if request.resumesRoom { self?.failInitialResume() }
                    self?.clearTransportRequest()
                }
            } catch {
                if self?.pendingTransport?.id == request.id { self?.rejectTransport() }
            }
        }
    }

    func rejectTransport() {
        guard let pendingTransport else { return }
        clearTransportRequest()
        if pendingTransport.resumesRoom {
            failInitialResume()
        } else {
            transportFailure = String(localized: "Silo couldn’t confirm that room command.")
        }
    }

    private func authorizesInitialResume(at position: Double) -> Bool {
        guard !stopped, room.role == .host, showsTransport, room.playback == .waiting,
              let sessionID, room.attachedSessionID == sessionID, let applied,
              applied.id == requestedCommand, applied.playbackState == .waiting, applied.position == 0,
              room.anchorPosition == 0, sourceSeekRange?.contains(position) == true,
              case .awaitingSeek(let requested) = initialResume, requested == position else { return false }
        return true
    }

    private func failInitialResume() {
        initialResume = .failed
        transportFailure = SiloWatchTogetherError.resumeUnconfirmed.localizedDescription
    }

    private func allowsInitialReport(_ command: SiloRoomTransportCommand) -> Bool {
        switch initialResume {
        case nil:
            return true
        case .failed:
            return room.playback != .waiting
        case .awaitingSource(let position):
            if abs(command.position - position) < 0.4 {
                initialResume = nil
                return true
            }
            initialResume = .awaitingSeek(position)
            guard authorizesInitialResume(at: position) else {
                failInitialResume()
                return room.playback != .waiting
            }
            sendTransport(.seek, to: position, wasPaused: false, resumesRoom: true)
            return false
        case .awaitingSeek(let position):
            if abs(command.position - position) < 0.4 {
                initialResume = nil
                return true
            }
            if room.playback != .waiting || command.position != 0 {
                if pendingTransport?.resumesRoom == true { clearTransportRequest() }
                failInitialResume()
            }
            return room.playback != .waiting
        }
    }

    private func authorizesTransport(_ action: SiloRoomTransportCommand.Action) -> Bool {
        guard !stopped, showsTransport, let sessionID, room.attachedSessionID == sessionID,
              player.currentItem?.status == .readyToPlay else { return false }
        if action == .seek, let failedSeekCommand, failedSeekCommand == requestedCommand {
            return (room.playback == .paused || room.playback == .playing) && sourceSeekRange != nil
        }
        guard let applied, applied.id == requestedCommand, applied.playbackState == room.playback else { return false }
        switch action {
        case .play: return room.playback == .paused
        case .pause: return room.playback == .playing
        case .seek:
            return (room.playback == .paused || room.playback == .playing) && sourceSeekRange != nil
        }
    }

    private func clearTransportRequest() {
        pendingTransport = nil
        requesting?.cancel()
        requesting = nil
    }

    func receive(_ command: SiloRoomTransportCommand, clockOffset: TimeInterval) {
        guard !stopped, recovery != .suspended, let sessionID, room.attachedSessionID == sessionID,
              command.selectionRevision == epoch.revision,
              command.sessionID == nil || command.sessionID == sessionID, command.id != requestedCommand,
              !command.id.isEmpty, command.position.isFinite, command.position >= 0, let executeAt = command.date else { return }
        if let pendingTransport, pendingTransport.action == command.action {
            var matchesRequest = !pendingTransport.resumesRoom
            if pendingTransport.resumesRoom, case .awaitingSeek(let position) = initialResume {
                matchesRequest = abs(command.position - position) < 0.4
            }
            if matchesRequest {
                clearTransportRequest()
                transportFailure = nil
            }
        }
        requestedCommand = command.id
        reachedEpisodeEnd = false
        applied = nil
        failedSeekCommand = nil
        commanding?.cancel()
        discardCandidatePlayer()
        player.cancelPendingPrerolls()
        commanding = Task { [weak self] in
            do {
                let localExecution = executeAt.addingTimeInterval(-clockOffset)
                let delay = localExecution.timeIntervalSinceNow
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                guard let self else { return }
                try await self.apply(command, executeAt: localExecution)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(error)
            }
        }
    }

    var canCorrelateEpisodeEnd: Bool {
        guard !stopped, failure == nil, endObserver != nil, let plan = displayedPlan, let duration = plan.sourceDuration,
              let item = player.currentItem, matchesSourceEnd(item: item, plan: plan) else { return false }
        let elapsed = item.currentTime().seconds
        return reachedEpisodeEnd || (elapsed.isFinite && abs(plan.sourcePosition(elapsed) - duration) <= 2.2)
    }

    @discardableResult
    func stop(preservingEpisodeEnd: Bool = false) -> Task<Bool, Never> {
        if let teardown { return teardown }
        stopped = true
        subtitleChoice = .off
        clearPersonalSubtitle()
        preservesEndNotification = preservingEpisodeEnd && !reachedEpisodeEnd
        clearTransportRequest()
        let opening = opening
        opening?.cancel()
        commanding?.cancel()
        reporting?.cancel()
        reattachment?.cancel()
        discardCandidatePlayer()
        player.cancelPendingPrerolls()
        player.pause()
        let position = player.currentTime().seconds
        if !preservesEndNotification { clearEndedItem() }
        let session = session
        let displayedPlan = displayedPlan
        let reanchor = reanchoring?.task
        self.session = nil
        let awaitsEndNotification = preservesEndNotification
        let teardown = Task { [weak self] in
            if awaitsEndNotification {
                // A frame can arrive just before AVFoundation delivers the queued end notification.
                try? await Task.sleep(for: .milliseconds(250))
                self?.clearEndedItem()
            }
            // A dispatched start may still return a session after the room moves to the lobby.
            guard await opening?.value != false else { return false }
            guard let session else { return true }
            _ = try? await reanchor?.value
            return await Self.release(session, at: position, displayed: displayedPlan)
        }
        self.teardown = teardown
        return teardown
    }

    private static func release(_ session: SiloPlaybackSession, at position: Double? = nil,
                                displayed: SiloPlaybackPlan? = nil) async -> Bool {
        do {
            try await session.stop(playerSeconds: position, plan: displayed ?? session.plan)
            return true
        } catch {
            return false
        }
    }

    private func apply(_ command: SiloRoomTransportCommand, executeAt: Date) async throws {
        try checkCurrent(command)
        guard let session, let plan = displayedPlan, let item = player.currentItem else { throw CancellationError() }
        let playable = player
        try await waitUntilReady(item, for: command)
        let target = projectedPosition(command, executeAt: executeAt)
        if let duration = plan.roomReanchorDuration {
            _ = try? await reanchoring?.task.value
            try checkCurrent(command)
            let serverUsesDisplayedPlan = await session.isCurrentRoomPlan(plan)
            if !serverUsesDisplayedPlan || !canSeek(target, in: item, plan: plan) {
                do {
                    guard command.position < duration else { throw SiloClientError.incompatibleStream }
                    try await replaceWindow(session, for: command, executeAt: executeAt)
                } catch SiloClientError.http(let status) where status == 404 || status == 410 {
                    throw SiloClientError.http(status)
                } catch {
                    try checkCurrent(command)
                    failedSeekCommand = command.id
                    if case .awaitingSeek = initialResume {
                        failInitialResume()
                    } else {
                        transportFailure = String(localized: "Silo couldn’t seek to the requested room position.")
                    }
                    return
                }
            } else {
                try await prepare(playable, item: item, plan: plan, target: target, command: command)
            }
        } else {
            try await prepare(playable, item: item, plan: plan, target: target, command: command)
        }
        try checkCurrent(command)
        if initialResume != .failed { transportFailure = nil }
        applied = command
        if recovery == .awaitingTransport {
            recovery = nil
            reattachment = nil
            lastReport = .distantPast
            lastSessionReport = .distantPast
            beginReports()
        }
        if command.playbackState == .playing {
            status = String(localized: "Room Playback")
            player.play()
        } else {
            status = command.playbackState == .waiting ? String(localized: "Waiting for Room") : String(localized: "Room Paused")
        }
        try await report()
    }

    private func replaceWindow(_ session: SiloPlaybackSession, for command: SiloRoomTransportCommand,
                               executeAt: Date) async throws {
        try checkCurrent(command)
        let request = UUID()
        let task = Task { [profile = client.profile] in
            try await session.reanchorRoomPlayback(to: command.position, forProfile: profile)
        }
        reanchoring = (request, task)
        defer { if reanchoring?.id == request { reanchoring = nil } }
        let plan = try await task.value
        try checkCurrent(command)
        let item = AVPlayerItem(url: plan.url)
        let replacement = AVPlayer(playerItem: item)
        candidatePlayer = replacement
        defer { if candidatePlayer === replacement { discardCandidatePlayer() } }
        try await waitUntilReady(item, for: command)
        let target = projectedPosition(command, executeAt: executeAt)
        try await prepare(replacement, item: item, plan: plan, target: target, command: command)
        try checkCurrent(command)
        let landed = replacement.currentTime().seconds
        guard landed.isFinite, abs(plan.sourcePosition(landed) - target) < 0.4 else {
            throw SiloClientError.playbackUnavailable
        }
        replacement.isMuted = player.isMuted
        player.pause()
        player.replaceCurrentItem(with: nil)
        player = replacement
        displayedPlan = plan
        observeEnd(of: item, plan: plan)
        applySubtitlePlan(plan)
        candidatePlayer = nil
    }

    private func observeEnd(of item: AVPlayerItem, plan: SiloPlaybackPlan) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        reachedEpisodeEnd = false
        guard room.role == .host, let identity = SiloEpisodeIdentity(epoch.contentID), identity.season > 0,
              plan.sourceDuration != nil, plan.fileID.utf8.elementsEqual(epoch.fileID.utf8) else { return }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                              object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recordEpisodeEnd(of: item, plan: plan) }
        }
    }

    private func recordEpisodeEnd(of item: AVPlayerItem, plan: SiloPlaybackPlan) {
        guard !stopped || preservesEndNotification, player.currentItem === item,
              let sessionID, room.attachedSessionID == sessionID, let applied, applied.id == requestedCommand,
              applied.playbackState == .playing, let duration = plan.sourceDuration,
              matchesSourceEnd(item: item, plan: plan) else { return }
        let position = item.currentTime().seconds
        guard position.isFinite, abs(plan.sourcePosition(position) - duration) <= 0.5 else { return }
        reachedEpisodeEnd = true
    }

    private func matchesSourceEnd(item: AVPlayerItem, plan: SiloPlaybackPlan) -> Bool {
        let extent = item.duration.seconds
        guard let duration = plan.sourceDuration, extent.isFinite, extent > 0 else { return false }
        return abs(plan.sourcePosition(extent) - duration) <= 0.5
    }

    private func clearEndedItem() {
        preservesEndNotification = false
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player.replaceCurrentItem(with: nil)
    }

    private func discardCandidatePlayer() {
        candidatePlayer?.cancelPendingPrerolls()
        candidatePlayer?.replaceCurrentItem(with: nil)
        candidatePlayer = nil
    }

    private func projectedPosition(_ command: SiloRoomTransportCommand, executeAt: Date) -> Double {
        command.position + (command.playbackState == .playing ? max(0, -executeAt.timeIntervalSinceNow) : 0)
    }

    private func checkCurrent(_ command: SiloRoomTransportCommand) throws {
        guard !stopped, !Task.isCancelled, requestedCommand == command.id,
              room.selectionRevision == command.selectionRevision else { throw CancellationError() }
    }

    private func waitUntilReady(_ item: AVPlayerItem, for command: SiloRoomTransportCommand) async throws {
        for _ in 0..<80 where item.status == .unknown {
            try await Task.sleep(for: .milliseconds(200))
        }
        try checkCurrent(command)
        guard item.status == .readyToPlay else { throw SiloClientError.playbackUnavailable }
    }

    private func canSeek(_ target: Double, in item: AVPlayerItem, plan: SiloPlaybackPlan) -> Bool {
        let position = target - plan.timelineOffset
        guard position.isFinite, position >= 0 else { return false }
        if plan.roomReanchorDuration != nil {
            return item.seekableTimeRanges.contains {
                let range = $0.timeRangeValue
                return position >= range.start.seconds && position < range.end.seconds
            }
        }
        return item.duration.seconds.isFinite && position < item.duration.seconds
    }

    private func prepare(_ playable: AVPlayer, item: AVPlayerItem, plan: SiloPlaybackPlan,
                         target: Double, command: SiloRoomTransportCommand) async throws {
        try checkCurrent(command)
        guard canSeek(target, in: item, plan: plan) else { throw SiloClientError.incompatibleStream }
        playable.pause()
        let position = CMTime(seconds: target - plan.timelineOffset, preferredTimescale: 600)
        let done = await playable.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero)
        try checkCurrent(command)
        guard done else { throw SiloClientError.playbackUnavailable }
        let buffered = await withCheckedContinuation { (reply: CheckedContinuation<Bool, Never>) in
            playable.preroll(atRate: 1) { reply.resume(returning: $0) }
        }
        try checkCurrent(command)
        guard buffered, await client.isCurrent() else { throw SiloClientError.playbackUnavailable }
        try checkCurrent(command)
    }

    private func beginReports() {
        reporting = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(500))
                    guard let self else { return }
                    try await self.report()
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.fail(error)
                    return
                }
            }
        }
    }

    private func report() async throws {
        guard !stopped, recovery == nil, let session, let displayedPlan, let sessionID, let applied, applied.id == requestedCommand,
              room.attachedSessionID == sessionID, await client.isCurrent(),
              allowsInitialReport(applied) else { return }
        let media = player.currentTime().seconds
        guard media.isFinite else { return }
        let position = displayedPlan.sourcePosition(media)
        let waiting = room.playback == .waiting
        if waiting {
            guard applied.playbackState == .waiting,
                  !(room.members ?? []).contains(where: { $0.isSelf && $0.isPlaybackReady }),
                  abs(position - applied.position) <= 1 else { return }
        } else {
            guard applied.playbackState != .waiting, Date.now.timeIntervalSince(lastReport) >= 1.3 else { return }
            if applied.playbackState == .playing && player.timeControlStatus != .playing { return }
        }
        try await send(.report(session: sessionID, command: applied.id, position: position,
                               paused: player.rate == 0, ready: waiting))
        lastReport = .now
        if Date.now.timeIntervalSince(lastSessionReport) >= 5 {
            lastSessionReport = .now
            try await session.progress(playerSeconds: media, paused: player.rate == 0, timeout: 5)
        }
    }

    private func fail(_ error: any Error) {
        failure = error.localizedDescription
        stop()
    }
}

struct SiloWatchTogetherPlaybackView: View {
    let playback: SiloWatchTogetherPlayback
    let lobby: SiloWatchTogetherLobby?
    let close: () -> Void
    @AppStorage(CaptionAppearance.storageKey) private var captionAppearanceData = Data()
    #if os(iOS)
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var chrome = PlaybackChromeVisibility()
    @State private var seekDraft: Double?
    @State private var isScrubbing = false
    #endif

    var body: some View {
        #if os(iOS)
        surface
            .playbackChromeAutoHide($chrome, while: playback.isPlaying && !keepsControlsVisible)
            .onChange(of: playback.isPlaying) { _, _ in chrome.reveal() }
        #else
        surface.onPlayPauseCommand { playback.requestTransport(playback.transportToggle) }
        #endif
    }

    private var surface: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: playback.player)
                .disabled(true)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .ignoresSafeArea()
            #if os(iOS)
            Color.clear.contentShape(Rectangle())
                .onTapGesture {
                    if keepsControlsVisible { chrome.reveal() }
                    else { chrome.toggle() }
                }
                .accessibilityHidden(true)
            #endif
            if let failure = playback.failure {
                ContentUnavailableView("Couldn’t Play the Room", systemImage: "exclamationmark.circle",
                                       description: Text(failure))
                    .environment(\.colorScheme, .dark)
            }
        }
        .overlay(alignment: .bottom) {
            if playback.selectedSubtitle != nil {
                let appearance = CaptionAppearance(data: captionAppearanceData)
                GeometryReader { geometry in
                    TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                        if let text = playback.captionText {
                            NativeCaptionText(text: text, appearance: appearance)
                                .padding(.horizontal)
                                .padding(.bottom, 44 + geometry.size.height * appearance.renderedOffset)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text(verbatim: text))
                                .accessibilityIdentifier("silo.watchTogether.player.caption")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
                .allowsHitTesting(false)
            }
        }
        .safeAreaInset(edge: .top) { roomChrome(header) }
        .safeAreaInset(edge: .bottom) {
            if playback.showsTransport, playback.failure == nil {
                roomChrome(transportControls)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Button("Close Player", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("silo.watchTogether.player.close")
            VStack(alignment: .leading, spacing: 2) {
                Text(playback.title).font(.headline).accessibilityAddTraits(.isHeader)
                Text(playback.status).font(.caption)
                    .accessibilityIdentifier("silo.watchTogether.player.status")
                if let failure = playback.subtitleFailure { Text(failure).font(.caption) }
            }
            Spacer()
            if !playback.subtitleTracks.isEmpty {
                Menu("Subtitles", systemImage: "captions.bubble") {
                    Button { playback.chooseSubtitle(nil) } label: {
                        if playback.selectedSubtitle == nil { Label("Off", systemImage: "checkmark") }
                        else { Text("Off") }
                    }
                    ForEach(playback.subtitleTracks) { track in
                        Button { playback.chooseSubtitle(track) } label: {
                            if playback.selectedSubtitle == track { Label(track.title, systemImage: "checkmark") }
                            else { Text(track.title) }
                        }
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("silo.watchTogether.player.subtitles")
            }
            if let lobby, lobby.playback?.id == playback.id, lobby.mayStopPlayback {
                Button("Back to Lobby", systemImage: "stop.fill") { lobby.stopRoomPlayback() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(lobby.busy)
                    .accessibilityIdentifier("silo.watchTogether.player.stop")
            }
        }
        .foregroundStyle(.white)
        .padding()
        .background(.black.opacity(0.72))
    }

    private var transportControls: some View {
        let toggle = playback.transportToggle
        return VStack(spacing: 8) {
            if let failure = playback.transportFailure {
                Text(failure).font(.caption)
            }
            HStack(spacing: 18) {
                Button(toggle == .pause ? LocalizedStringKey("Pause") : LocalizedStringKey("Play"),
                       systemImage: toggle == .pause ? "pause.fill" : "play.fill") {
                    playback.requestTransport(toggle)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(!playback.allowsTransport(toggle))
                .accessibilityIdentifier("silo.watchTogether.player.transport")
                if let range = playback.sourceSeekRange {
                    #if os(iOS)
                    scrubber(in: range)
                    #else
                    seekButtons(in: range)
                    #endif
                }
            }
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(.white)
        .padding()
        .background(.black.opacity(0.72))
    }

    private func roomChrome<Content: View>(_ content: Content) -> some View {
        #if os(iOS)
        content.playbackChromeVisibility(keepsControlsVisible || chrome.isVisible)
            .simultaneousGesture(TapGesture().onEnded { chrome.reveal() })
        #else
        content
        #endif
    }

    #if os(iOS)
    private var keepsControlsVisible: Bool {
        voiceOverEnabled || !playback.isPlaying || playback.isRequestingTransport || isScrubbing
            || seekDraft != nil || playback.failure != nil || playback.transportFailure != nil || playback.subtitleFailure != nil
    }

    private func scrubber(in range: ClosedRange<Double>) -> some View {
        HStack(spacing: 12) {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let position = min(range.upperBound, max(range.lowerBound, seekDraft ?? playback.sourcePosition ?? range.lowerBound))
                Slider(value: Binding(get: { position }, set: { seekDraft = $0 }), in: range, onEditingChanged: { editing in
                    isScrubbing = editing
                    chrome.reveal()
                }) { Text("Playback Position") }
                    .disabled(!playback.allowsTransport(.seek))
                    .accessibilityValue(Duration.seconds(position).formatted(.time(pattern: .hourMinuteSecond)))
                    .accessibilityIdentifier("silo.watchTogether.player.position")
            }
            Button("Jump to Position", systemImage: "location") {
                guard let seekDraft else { return }
                self.seekDraft = nil
                isScrubbing = false
                chrome.reveal()
                playback.requestTransport(.seek, to: seekDraft)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(seekDraft == nil || !playback.allowsTransport(.seek))
            .accessibilityIdentifier("silo.watchTogether.player.jump")
        }
        .onDisappear {
            seekDraft = nil
            isScrubbing = false
        }
    }
    #else
    private func seekButtons(in range: ClosedRange<Double>) -> some View {
        let skips = PlaybackSkipPreferences()
        return HStack {
            Button(skips.backward.title(for: .backward), systemImage: skips.backward.symbol(for: .backward)) {
                guard let position = playback.sourcePosition else { return }
                playback.requestTransport(.seek, to: max(range.lowerBound, position + skips.offset(for: .backward)))
            }
            Button(skips.forward.title(for: .forward), systemImage: skips.forward.symbol(for: .forward)) {
                guard let position = playback.sourcePosition else { return }
                playback.requestTransport(.seek, to: min(range.upperBound, position + skips.offset(for: .forward)))
            }
        }
        .buttonStyle(.bordered)
        .disabled(!playback.allowsTransport(.seek))
    }
    #endif
}
