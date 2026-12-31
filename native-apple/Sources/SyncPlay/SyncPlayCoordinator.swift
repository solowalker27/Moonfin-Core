import AVFoundation
import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

struct SyncPlaySelection: Equatable, Identifiable {
    let item: SyncPlayQueueItem
    let position: TimeInterval

    let id = UUID().uuidString
}

@MainActor @Observable
final class SyncPlayCoordinator {
    private(set) var groups: [SyncPlayGroup] = []
    private(set) var confirmedAvailableGroups = false
    private(set) var selection: SyncPlaySelection?
    private(set) var detachedPlaybackID: String?
    private(set) var loading = false
    private(set) var changingMembership = false
    private(set) var isReconnecting = false
    private(set) var pausedVideoHandoffBlocked = false
    private(set) var ignoreWait = false
    private(set) var changingIgnoreWait = false
    private(set) var editingUpcomingOccurrence = false
    private(set) var changingQueueMode = false
    private(set) var queueTitles: [String: String] = [:]
    var error: String?

    var group: SyncPlayGroup? { state.group }
    var queue: SyncPlayQueue? { state.queue }

    @ObservationIgnored private let client: SyncPlayClient
    private var state = SyncPlayGroupState()
    @ObservationIgnored private var socketSession: URLSession?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var keepAlive: Task<Void, Never>?
    @ObservationIgnored private var socketReader: Task<Void, Never>?
    @ObservationIgnored private var clockSync: Task<Void, Never>?
    @ObservationIgnored private var commandTimer: Task<Void, Never>?
    @ObservationIgnored private var commandApplication: Task<Void, Never>?
    @ObservationIgnored private var readyPending = false
    @ObservationIgnored private var bufferingReported = false
    @ObservationIgnored private var mostRecentCommand: SyncPlayCommand?
    @ObservationIgnored private var commandToApply: SyncPlayCommand?
    @ObservationIgnored private var clockSample: SyncPlayTimeSample?
    private struct PlaybackDeparture {
        let groupID: String
        let selectionID: String
        var acknowledged = false
    }

    @ObservationIgnored private var playbackDeparture: PlaybackDeparture?
    @ObservationIgnored private var activePlayerID: String?
    @ObservationIgnored private weak var activePlayer: NativePlayerSession?
    @ObservationIgnored private var membershipAttempt = 0
    @ObservationIgnored private var membershipReceipt = 0
    private struct PausedVideoRejoin {
        let selection: SyncPlaySelection
        let item: AVPlayerItem
        let playSessionID: String
        let wasPlaying: Bool
        var joined = false
        var snapshot: SyncPlayQueue?
        var command: SyncPlayCommand?
        var invalidatedByStop = false
    }
    @ObservationIgnored private var pausedVideoRejoin: PausedVideoRejoin?
    @ObservationIgnored private var albumHandoffID: UUID?
    #if os(tvOS)
    @ObservationIgnored private var compensatingAlbumJoinGroupID: String?
    #endif
    @ObservationIgnored private var verifiedSelectionItem: (selectionID: String, item: MediaItem)?
    #if os(tvOS)
    @ObservationIgnored private var tvMusicTransportAttempt: UUID?
    var hasPendingTVMusicTransport: Bool { tvMusicTransportAttempt != nil }
    #endif
    @ObservationIgnored private var clockJitter: TimeInterval = 0
    @ObservationIgnored private var syncPoint: SyncPlayCommand?
    @ObservationIgnored private var drift = SyncPlayDriftCorrection()
    @ObservationIgnored private var nextDriftCheck: TimeInterval = 0
    @ObservationIgnored private var driftSeek: Task<Void, Never>?
    @ObservationIgnored private var driftAdjustment: Task<Void, Never>?

    init(session: ServerSession) {
        client = SyncPlayClient(server: MediaServer(session: session))
    }

    deinit {
        socket?.cancel(with: .goingAway, reason: nil)
        socketSession?.invalidateAndCancel()
        socketReader?.cancel()
        keepAlive?.cancel()
        clockSync?.cancel()
        commandTimer?.cancel()
        driftAdjustment?.cancel()
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        confirmedAvailableGroups = false
        defer { loading = false }
        do {
            let availableGroups = try await client.groups()
            try Task.checkCancellation()
            groups = availableGroups
            confirmedAvailableGroups = true
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    func create(_ name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await changeMembership(.create(trimmed))
    }

    func join(_ group: SyncPlayGroup) async {
        await changeMembership(.join(group.id))
    }

    func leave() async {
        guard group != nil, !changingMembership else { return }
        changingMembership = true
        defer { changingMembership = false }
        do {
            _ = try await client.send(.leave)
            resetGroup()
            disconnectSocket()
            await refresh()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func leaveCurrentPlayback(_ selection: SyncPlaySelection, player: NativePlayerSession) async throws {
        guard let groupID = group?.id, !isReconnecting, !changingMembership,
              self.selection?.id == selection.id, activePlayerID == selection.id, activePlayer === player else {
            throw CancellationError()
        }

        changingMembership = true
        playbackDeparture = PlaybackDeparture(groupID: groupID, selectionID: selection.id)
        defer {
            if playbackDeparture?.selectionID == selection.id {
                playbackDeparture = nil
                changingMembership = false
            }
        }

        do {
            _ = try await client.send(.leave)
        } catch {
            guard playbackDeparture?.acknowledged == true else { throw error }
        }
        guard playbackDeparture?.selectionID == selection.id else { throw CancellationError() }
        playbackDeparture?.acknowledged = true

        let previousSeek = driftSeek
        let previousCommand = commandApplication
        clearCommand()
        await previousSeek?.value
        await previousCommand?.value
        guard playbackDeparture?.selectionID == selection.id, group?.id == groupID,
              self.selection?.id == selection.id, activePlayer === player else { throw CancellationError() }

        detachedPlaybackID = selection.id
        resetGroup()
        disconnectSocket()
        await refresh()
    }

    func recoverConnection() async {
        guard let groupID = group?.id, !changingMembership, !isReconnecting else { return }
        isReconnecting = true
        membershipAttempt += 1
        let attempt = membershipAttempt
        let pausedVideo = pausedVideoRejoinCandidate()
        pausedVideoHandoffBlocked = false
        defer {
            if membershipAttempt == attempt {
                if !pausedVideoHandoffBlocked { pausedVideoRejoin = nil }
                isReconnecting = false
            }
        }

        disconnectSocket()
        clockSync?.cancel()
        clockSync = nil
        let previousSeek = driftSeek
        let previousCommand = commandApplication
        clearCommand()
        activePlayer?.player.pause()
        await previousSeek?.value
        await previousCommand?.value

        for delay in [0, 1, 3] {
            do {
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                guard group?.id == groupID, membershipAttempt == attempt else { return }
                pausedVideoRejoin = pausedVideo
                activePlayer?.player.pause()
                try await connect()
                guard group?.id == groupID, membershipAttempt == attempt else { return }
                clockSample = (try? await client.timeSample()) ?? clockSample
                guard group?.id == groupID, membershipAttempt == attempt else { return }
                let receipt = membershipReceipt
                _ = try await client.send(.join(groupID))
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(pausedVideo == nil ? 3 : 8)
                while clock.now < deadline, group?.id == groupID, membershipAttempt == attempt, socket != nil {
                    if membershipReceipt != receipt {
                        if pausedVideoRejoin == nil { return }
                        if await restorePausedVideoRejoin(attempt: attempt) { return }
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
            } catch is CancellationError {
                return
            } catch {
                guard membershipAttempt == attempt else { return }
            }
            if membershipAttempt == attempt { disconnectSocket() }
        }

        guard group?.id == groupID, membershipAttempt == attempt else { return }
        resetGroup()
        error = "Couldn’t reconnect to the SyncPlay group."
    }

    private func pausedVideoRejoinCandidate() -> PausedVideoRejoin? {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone,
           let selection, queue?.currentItem == selection.item, activePlayerID == selection.id,
           let player = activePlayer, player.isExactJellyfinSyncPlayOriginal,
           let item = player.player.currentItem, let playSessionID = player.resolvedPlaySessionID {
            let wasPlaying = group?.state == .playing && player.player.timeControlStatus == .playing && player.player.rate > 0
            if player.player.rate == 0 || wasPlaying {
                return PausedVideoRejoin(selection: selection, item: item, playSessionID: playSessionID,
                                        wasPlaying: wasPlaying)
            }
        }
        #endif
        return nil
    }

    private func restorePausedVideoRejoin(attempt: Int) async -> Bool {
        guard let recovery = pausedVideoRejoin, let snapshot = recovery.snapshot,
              let player = activePlayer, activePlayerID == recovery.selection.id, player.isReadyForSyncPlay,
              player.player.currentItem === recovery.item, player.resolvedPlaySessionID == recovery.playSessionID else { return false }
        #if os(iOS)
        if let successor = snapshot.currentItem, successor.itemID != recovery.selection.item.itemID {
            return await replacePausedVideoRejoin(recovery, snapshot: snapshot, successor: successor,
                                                  player: player, attempt: attempt)
        }
        #endif
        guard let duration = player.navigationDuration, snapshot.startPosition < duration else { return false }
        if abs(player.navigationPosition - snapshot.startPosition) > 0.05 {
            guard await player.seekFromNavigation(to: snapshot.startPosition, reportsActivity: false) else { return false }
        }
        guard !Task.isCancelled, membershipAttempt == attempt, socket != nil,
              let current = pausedVideoRejoin, current.snapshot == snapshot,
              selection?.id == recovery.selection.id, activePlayer === player,
              player.player.currentItem === recovery.item, player.resolvedPlaySessionID == recovery.playSessionID,
              abs(player.navigationPosition - snapshot.startPosition) <= 0.05 else { return false }

        pausedVideoRejoin = nil
        readyPending = true
        startClockSync()
        if let command = current.command { receive(command) }
        return true
    }

    #if os(iOS)
    private func replacePausedVideoRejoin(_ recovery: PausedVideoRejoin, snapshot: SyncPlayQueue,
                                         successor: SyncPlayQueueItem, player: NativePlayerSession, attempt: Int) async -> Bool {
        guard !snapshot.isPlaying, let groupID = group?.id else { return false }
        let changed: LocalizedStringResource = "The SyncPlay queue changed. Reconnect to continue."
        if recovery.invalidatedByStop { return blockPausedVideoHandoff(changed) }
        func ownsRejoin() -> Bool {
            !Task.isCancelled && membershipAttempt == attempt && group?.id == groupID && socket != nil
                && selection?.id == recovery.selection.id && activePlayer === player
        }
        let verified: MediaItem
        do {
            verified = try await client.authorizedSuccessor(successor.itemID)
        } catch {
            guard ownsRejoin(), pausedVideoRejoin?.snapshot == snapshot else { return false }
            return blockPausedVideoHandoff("Jellyfin couldn’t verify the next SyncPlay item.")
        }
        guard ownsRejoin(), pausedVideoRejoin?.snapshot == snapshot else { return false }
        guard pausedVideoRejoin?.invalidatedByStop != true else { return blockPausedVideoHandoff(changed) }
        switch SyncPlayPausedSuccessor(item: verified, expectedID: successor.itemID, sourcePosition: snapshot.startPosition) {
        case .invalid:
            return blockPausedVideoHandoff("Jellyfin couldn’t verify the next SyncPlay item.")
        case .legacy:
            publishPausedVideoSuccessor(verified, snapshot: snapshot, groupID: groupID)
            return true
        case .confirmPredecessor:
            break
        }

        let stopped = await player.confirmJellyfinStopForSyncPlayRejoin(item: recovery.item, playSessionID: recovery.playSessionID)
        guard ownsRejoin() else { return true }
        guard pausedVideoRejoin?.snapshot == snapshot, pausedVideoRejoin?.invalidatedByStop != true else {
            return blockPausedVideoHandoff(changed)
        }
        guard stopped else {
            return blockPausedVideoHandoff("Jellyfin couldn’t confirm that the previous SyncPlay video closed.")
        }
        publishPausedVideoSuccessor(verified, snapshot: snapshot, groupID: groupID)
        return true
    }

    private func publishPausedVideoSuccessor(_ item: MediaItem, snapshot: SyncPlayQueue, groupID: String) {
        let command = pausedVideoRejoin?.command
        pausedVideoRejoin = nil
        state.receive(.queue(groupID: groupID, snapshot))
        pruneQueueTitles(using: snapshot)
        publishSelection(from: snapshot, groupID: groupID, verifiedItem: item)
        startClockSync()
        if let command { receive(command) }
    }

    private func blockPausedVideoHandoff(_ message: LocalizedStringResource) -> Bool {
        pausedVideoHandoffBlocked = true
        error = String(localized: message)
        return true
    }
    #endif

    func closeConnection() {
        let shouldLeave = (group != nil || changingMembership) && playbackDeparture == nil
        detachedPlaybackID = nil
        membershipAttempt += 1
        resetGroup()
        disconnectSocket()
        if shouldLeave {
            let client = self.client
            Task { _ = try? await client.send(.leave) }
        }
    }

    func startQueue(_ items: [String], position: TimeInterval) async {
        guard !items.isEmpty else { return }
        await perform(.setQueue(items, index: 0, position: position))
    }

    #if os(iOS) || os(tvOS)
    struct AlbumQueue: Equatable {
        let itemIDs: [String]
        let index: Int

        func matches(_ queue: SyncPlayQueue, at ticks: Int64) -> Bool {
            queue.reason == .newPlaylist && queue.index == index && queue.items.map(\.itemID) == itemIDs
                && Set(queue.items.map(\.id)).count == itemIDs.count
                && abs(SyncPlayTime.ticks(queue.startPosition) - ticks) <= 1
        }
    }

    func createFromLocalAlbum(name: String, album: AlbumQueue,
                              isCurrent: () -> Bool, position: () -> Int64?,
                              retireLocalPlayback: () async -> Bool) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, album.itemIDs.indices.contains(album.index), group == nil,
              !changingMembership, !isReconnecting, albumHandoffID == nil, isCurrent() else {
            throw CancellationError()
        }

        let operation = UUID()
        albumHandoffID = operation
        detachedPlaybackID = nil
        changingMembership = true
        membershipAttempt += 1
        let attempt = membershipAttempt
        func ownsMembershipAttempt() -> Bool {
            albumHandoffID == operation && membershipAttempt == attempt
        }
        func requireCurrentAlbum() throws {
            try Task.checkCancellation()
            guard ownsMembershipAttempt(), isCurrent() else { throw CancellationError() }
        }
        defer {
            if albumHandoffID == operation { albumHandoffID = nil }
            if membershipAttempt == attempt { changingMembership = false }
        }

        func waitForConfirmation<Value>(_ confirmed: () -> Value?) async throws -> Value? {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(8)
            repeat {
                try requireCurrentAlbum()
                if let value = confirmed() { return value }
                try await clock.sleep(for: .milliseconds(100))
            } while clock.now < deadline
            return nil
        }

        var createdID: String?
        do {
            try await connect()
            clockSample = try? await client.timeSample()
            try requireCurrentAlbum()
            guard group == nil else { throw CancellationError() }

            let response = try await client.send(.create(name))
            let created = try JSONDecoder().decode(SyncPlayGroup.self, from: response)
            guard created.name == name, !created.id.isEmpty,
                  created.participants == [client.server.session.userName] else {
                throw PlaybackFailure("Jellyfin didn’t confirm the group membership.")
            }
            createdID = created.id
            guard try await waitForConfirmation({ group?.id == created.id ? group : nil }) != nil else {
                throw PlaybackFailure("Jellyfin didn’t confirm the group membership.")
            }
            guard queue?.items.isEmpty != false, let ticks = position() else { throw CancellationError() }

            _ = try await client.send(.setQueue(album.itemIDs, index: album.index, position: SyncPlayTime.seconds(ticks)))
            guard let confirmed = try await waitForConfirmation({ () -> SyncPlayQueue? in
                guard group?.id == created.id, let queue, album.matches(queue, at: ticks) else { return nil }
                return queue
            }), let current = confirmed.currentItem else {
                throw PlaybackFailure("Jellyfin didn’t confirm the queue edit.")
            }
            guard await retireLocalPlayback() else {
                throw PlaybackFailure("Jellyfin couldn’t confirm that the current title stopped.")
            }
            try requireCurrentAlbum()
            guard group?.id == created.id, queue?.currentItem == current,
                  queue.map({ album.matches($0, at: ticks) }) == true else { throw CancellationError() }

            publishSelection(from: confirmed, groupID: created.id)
        } catch {
            if ownsMembershipAttempt(), let createdID, group?.id == createdID {
                do {
                    _ = try await client.send(.leave)
                } catch {
                    if ownsMembershipAttempt(), group?.id == createdID {
                        resetGroup()
                        disconnectSocket()
                        throw PlaybackFailure("Jellyfin couldn’t confirm that the new SyncPlay group was left.")
                    }
                }
                if ownsMembershipAttempt(), group?.id == createdID || group == nil {
                    resetGroup()
                    disconnectSocket()
                }
            } else if ownsMembershipAttempt(), group == nil {
                disconnectSocket()
            }
            throw error
        }
    }

    #endif

    #if os(iOS) || os(tvOS)
    func joinFromLocalAlbum(_ requestedGroup: SyncPlayGroup, isCurrent: () -> Bool,
                            retireLocalPlayback: () async -> Bool) async throws {
        guard group == nil, !changingMembership, !isReconnecting, albumHandoffID == nil, isCurrent(),
              confirmedAvailableGroups,
              groups.contains(where: { $0.id == requestedGroup.id && $0.name == requestedGroup.name })
        else { throw CancellationError() }

        let operation = UUID()
        albumHandoffID = operation
        detachedPlaybackID = nil
        changingMembership = true
        membershipAttempt += 1
        let attempt = membershipAttempt
        func ownsMembershipAttempt() -> Bool {
            albumHandoffID == operation && membershipAttempt == attempt
        }
        func requireCurrentAlbum() throws {
            try Task.checkCancellation()
            guard ownsMembershipAttempt(), isCurrent() else { throw CancellationError() }
        }
        defer {
            if albumHandoffID == operation { albumHandoffID = nil }
            if membershipAttempt == attempt { changingMembership = false }
        }

        let target = requestedGroup.id
        var joined = false
        do {
            let available = try await client.groups()
            try requireCurrentAlbum()
            guard available.contains(where: { $0.id == target && $0.name == requestedGroup.name
                && ($0.state == .playing || $0.state == .paused) }) else {
                throw PlaybackFailure("This SyncPlay group is no longer playing an available track.")
            }
            try await connect()
            clockSample = try? await client.timeSample()
            try requireCurrentAlbum()
            guard group == nil else { throw CancellationError() }

            _ = try await client.send(.join(target))
            joined = true
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(8)
            var confirmed: SyncPlayQueue?
            repeat {
                try requireCurrentAlbum()
                if group?.id == target, let queue, let current = queue.currentItem, !current.id.isEmpty,
                   !current.itemID.isEmpty, Set(queue.items.map(\.id)).count == queue.items.count {
                    confirmed = queue
                    break
                }
                try await clock.sleep(for: .milliseconds(100))
            } while clock.now < deadline

            guard let confirmed, let occurrence = confirmed.currentItem else {
                throw PlaybackFailure("Jellyfin didn’t confirm the group’s current track.")
            }
            let item = try await client.server.item(occurrence.itemID)
            try requireCurrentAlbum()
            guard item.id == occurrence.itemID, item.type == "Audio", !item.isAudiobook, !item.hasChildren else {
                throw PlaybackFailure("This SyncPlay group is not playing a music track.")
            }

            func matchesConfirmedQueue() -> Bool {
                group?.id == target && queue?.items == confirmed.items && queue?.index == confirmed.index
                    && queue?.startPosition == confirmed.startPosition
            }

            guard matchesConfirmedQueue() else {
                throw PlaybackFailure("The SyncPlay group’s current track changed.")
            }
            guard await retireLocalPlayback() else {
                throw PlaybackFailure("Jellyfin couldn’t confirm that the current title stopped.")
            }
            try requireCurrentAlbum()
            guard matchesConfirmedQueue() else {
                throw PlaybackFailure("The SyncPlay group’s current track changed.")
            }
            publishSelection(from: confirmed, groupID: target, verifiedItem: item)
        } catch {
            if ownsMembershipAttempt(), joined, group?.id == target {
                #if os(tvOS)
                compensatingAlbumJoinGroupID = target
                defer { compensatingAlbumJoinGroupID = nil }
                #endif
                do {
                    _ = try await client.send(.leave)
                } catch {
                    if ownsMembershipAttempt(), group?.id == target {
                        resetGroup()
                        disconnectSocket()
                        throw PlaybackFailure("Jellyfin couldn’t confirm that the SyncPlay group was left.")
                    }
                }
                if ownsMembershipAttempt(), group?.id == target || group == nil {
                    resetGroup()
                    disconnectSocket()
                }
            } else if ownsMembershipAttempt(), group == nil {
                disconnectSocket()
            }
            throw error
        }
    }
    #endif

    func verifiedItem(for selection: SyncPlaySelection) -> MediaItem? {
        guard verifiedSelectionItem?.selectionID == selection.id else { return nil }
        return verifiedSelectionItem?.item
    }

    #if os(tvOS)
    func toggleTVMusicTransport(_ player: NativePlayerSession, selection: SyncPlaySelection) async {
        guard let group, tvMusicTransportAttempt == nil else { return }
        let groupID = group.id
        let membership = membershipAttempt
        func isCurrent() -> Bool {
            groupID == self.group?.id && membership == membershipAttempt
                && activePlayer === player && activePlayerID == selection.id && self.selection?.id == selection.id
                && queue?.currentItem?.id == selection.item.id && detachedPlaybackID != selection.id
                && !changingMembership && !isReconnecting && playbackDeparture == nil && albumHandoffID == nil
                && player.isReadyForSyncPlay && player.prompt == nil && !player.isFinished
        }

        guard isCurrent() else { return }
        let kind: SyncPlayCommand.Kind
        let request: SyncPlayRequest
        switch group.state {
        case .paused:
            kind = .unpause
            request = .play
        case .playing:
            kind = .pause
            request = .pause
        case .idle, .waiting:
            return
        }

        let attempt = UUID()
        let previous = mostRecentCommand
        tvMusicTransportAttempt = attempt
        defer {
            if tvMusicTransportAttempt == attempt { tvMusicTransportAttempt = nil }
        }
        do {
            _ = try await client.send(request)
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(8)
            repeat {
                guard isCurrent(), tvMusicTransportAttempt == attempt else { return }
                if let received = mostRecentCommand, received != previous, received.groupID == groupID,
                   received.kind == kind, received.playlistItemID == nil || received.playlistItemID == selection.item.id {
                    return
                }
                try await clock.sleep(for: .milliseconds(100))
            } while clock.now < deadline
            throw PlaybackFailure(String(localized: "Jellyfin didn’t confirm the group playback change."))
        } catch is CancellationError {
        } catch {
            guard isCurrent(), tvMusicTransportAttempt == attempt else { return }
            self.error = error.localizedDescription
        }
    }
    #endif

    func perform(_ request: SyncPlayRequest) async {
        guard group != nil, !isReconnecting, !pausedVideoHandoffBlocked, playbackDeparture == nil, albumHandoffID == nil else { return }
        do {
            if case .ignoreWait(let enabled) = request {
                try await setIgnoreWait(enabled)
            } else {
                _ = try await client.send(request)
            }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    func setIgnoreWait(_ enabled: Bool) async throws {
        guard let groupID = group?.id, !isReconnecting, !pausedVideoHandoffBlocked, !changingMembership,
              playbackDeparture == nil, !changingIgnoreWait, ignoreWait != enabled else {
            throw CancellationError()
        }
        let attempt = membershipAttempt
        changingIgnoreWait = true
        defer { changingIgnoreWait = false }

        var failure: (any Error)?
        do {
            _ = try await client.send(.ignoreWait(enabled))
        } catch {
            failure = error
        }
        guard group?.id == groupID, membershipAttempt == attempt, !isReconnecting,
              !changingMembership, playbackDeparture == nil else { throw CancellationError() }
        if let failure { throw failure }
        ignoreWait = enabled
    }

    enum QueueModeChange {
        case repeatMode(SyncPlayQueue.RepeatMode)
        case shuffle(SyncPlayQueue.ShuffleMode)

        var request: SyncPlayRequest {
            switch self {
            case .repeatMode(let mode): .repeatMode(mode)
            case .shuffle(let mode): .shuffle(mode)
            }
        }

        func matches(_ queue: SyncPlayQueue) -> Bool {
            switch self {
            case .repeatMode(let mode): queue.repeatMode == mode
            case .shuffle(let mode): queue.shuffleMode == mode
            }
        }
    }

    struct QueueModeScope: Equatable {
        fileprivate let groupID: String
        fileprivate let membershipAttempt: Int
    }

    var queueModeScope: QueueModeScope? {
        guard let groupID = group?.id, queue != nil, !changingMembership, !isReconnecting,
              !pausedVideoHandoffBlocked, playbackDeparture == nil else { return nil }
        return QueueModeScope(groupID: groupID, membershipAttempt: membershipAttempt)
    }

    var canChangeQueueMode: Bool {
        queueModeScope != nil && !changingQueueMode && !editingUpcomingOccurrence
    }

    func changeQueueMode(_ change: QueueModeChange, scope: QueueModeScope) async throws {
        guard canChangeQueueMode, queueModeScope == scope, let queue, !change.matches(queue) else {
            throw CancellationError()
        }

        changingQueueMode = true
        defer { changingQueueMode = false }
        do {
            _ = try await client.send(change.request)
        } catch {
            guard queueModeScope == scope else { throw CancellationError() }
            throw error
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(8)
        repeat {
            guard queueModeScope == scope else { throw CancellationError() }
            if let queue = self.queue, change.matches(queue) { return }
            try await clock.sleep(for: .milliseconds(100))
        } while clock.now < deadline
        throw PlaybackFailure("Jellyfin didn’t confirm the queue edit.")
    }

    enum QueueEdit {
        case move(by: Int)
        case remove

        func request(for occurrence: String, index: Int) -> SyncPlayRequest {
            switch self {
            case .move(let distance): .move(occurrence, index: index + distance)
            case .remove: .remove([occurrence], clear: false, clearPlayingItem: false)
            }
        }
    }

    func editUpcomingOccurrence(_ occurrence: String, edit: QueueEdit) async throws {
        guard let groupID = group?.id, let queue, let current = queue.currentItem,
              let active = selection, active.item == current, !changingMembership, !isReconnecting,
              !pausedVideoHandoffBlocked, playbackDeparture == nil, !editingUpcomingOccurrence, !changingQueueMode,
              Set(queue.items.map(\.id)).count == queue.items.count,
              let index = queue.items.firstIndex(where: { $0.id == occurrence }), index > queue.index else {
            throw CancellationError()
        }

        var expected = queue.items
        switch edit {
        case .move(let distance):
            guard distance == -1 || distance == 1 else { throw CancellationError() }
            let destination = index + distance
            guard expected.indices.contains(destination) else { throw CancellationError() }
            let moved = expected.remove(at: index)
            expected.insert(moved, at: destination)
        case .remove:
            expected.remove(at: index)
        }

        let attempt = membershipAttempt
        editingUpcomingOccurrence = true
        defer { editingUpcomingOccurrence = false }
        _ = try await client.send(edit.request(for: occurrence, index: index))
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(8)
        repeat {
            guard group?.id == groupID, membershipAttempt == attempt, selection?.id == active.id,
                  !changingMembership, !isReconnecting, playbackDeparture == nil else { throw CancellationError() }
            if self.queue?.items == expected { return }
            try await clock.sleep(for: .milliseconds(100))
        } while clock.now < deadline
        throw PlaybackFailure("Jellyfin didn’t confirm the queue edit.")
    }

    func finished(_ completed: SyncPlaySelection) async {
        guard completed.id == selection?.id, let action = state.finish(completed.item.id) else { return }
        await perform(action)
    }

    func loadQueueTitles() async {
        guard let groupID = group?.id else { return }
        let undecorated = Set(queue?.items.map(\.itemID) ?? []).filter { queueTitles[$0] == nil }
        let ids = Array(undecorated)
        for offset in stride(from: 0, to: ids.count, by: 30) {
            let batch = Array(ids[offset..<min(offset + 30, ids.count)])
            if let titles = try? await client.queueTitles(batch), !Task.isCancelled, group?.id == groupID {
                queueTitles.merge(titles) { _, new in new }
            }
        }
    }

    func play(_ player: NativePlayerSession, selection: SyncPlaySelection) async {
        guard self.selection?.id == selection.id else { return }
        activePlayer = player
        activePlayerID = selection.id
        await player.start()
        defer {
            if activePlayer === player {
                activePlayer = nil
                activePlayerID = nil
            }
        }

        while !Task.isCancelled, self.selection?.id == selection.id, activePlayer === player {
            if player.isReadyForSyncPlay {
                applyPendingCommand()
                await monitorBuffering(player, selection: selection)
                correctDrift(player, selection: selection)
            }
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return
            }
        }
    }

    private func changeMembership(_ action: SyncPlayRequest) async {
        guard group == nil, !changingMembership, albumHandoffID == nil else { return }
        detachedPlaybackID = nil
        changingMembership = true
        membershipAttempt += 1
        let attempt = membershipAttempt
        defer {
            if membershipAttempt == attempt { changingMembership = false }
        }
        do {
            try await connect()
            guard attempt == membershipAttempt else { return }
            clockSample = try? await client.timeSample()
            guard attempt == membershipAttempt else { return }
            _ = try await client.send(action)
            guard attempt == membershipAttempt else {
                _ = try? await client.send(.leave)
                return
            }
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(8)
            while group == nil, changingMembership, attempt == membershipAttempt, clock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            if group == nil, changingMembership, attempt == membershipAttempt {
                _ = try? await client.send(.leave)
                error = "Jellyfin didn’t confirm the group membership."
            }
        } catch is CancellationError {
        } catch {
            guard attempt == membershipAttempt else { return }
            self.error = "Couldn’t connect to SyncPlay. \(Self.connectionMessage(error))"
        }
    }

    private func connect() async throws {
        guard socket == nil else { return }
        let delegate = MediaServerSocketConnection()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        let connection = session.webSocketTask(with: try client.socketRequest())
        socketSession = session
        socket = connection
        connection.resume()
        do {
            try await delegate.waitUntilOpen()
        } catch {
            if socket === connection { disconnectSocket() }
            throw error
        }
        guard socket === connection else { throw CancellationError() }
        keepAlive = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(30))
                    try await connection.send(.string(#"{"MessageType":"KeepAlive"}"#))
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.socketLost(connection)
            }
        }
        socketReader = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let message = try await connection.receive()
                    guard !Task.isCancelled else { return }
                    let data: Data
                    switch message {
                    case .data(let bytes): data = bytes
                    case .string(let string): data = Data(string.utf8)
                    @unknown default: continue
                    }
                    if let event = try? JSONDecoder().decode(SyncPlayEvent.self, from: data) {
                        self?.receive(event)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.socketLost(connection)
            }
        }
    }

    private static func connectionMessage(_ error: Error) -> String {
        // WebSocket transport errors can contain an authenticated URL.
        if error is URLError { return "Check the server connection and try again." }
        return error.localizedDescription
    }

    private func disconnectSocket() {
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        socketSession?.invalidateAndCancel()
        socketSession = nil
        socketReader?.cancel()
        socketReader = nil
        keepAlive?.cancel()
        keepAlive = nil
    }

    private func socketLost(_ connection: URLSessionWebSocketTask) {
        guard socket === connection else { return }
        disconnectSocket()
        if group != nil, !pausedVideoHandoffBlocked {
            Task { [weak self] in await self?.recoverConnection() }
        } else if changingMembership {
            error = "The connection to the SyncPlay group was interrupted."
            resetGroup()
        }
    }

    private func resetGroup() {
        playbackDeparture = nil
        pausedVideoRejoin = nil
        pausedVideoHandoffBlocked = false
        state = SyncPlayGroupState()
        verifiedSelectionItem = nil
        selection = nil
        changingMembership = false
        isReconnecting = false
        ignoreWait = false
        queueTitles.removeAll()
        clearCommand()
        clockSample = nil
        clockJitter = 0
        clockSync?.cancel()
        clockSync = nil
    }

    private func receive(_ event: SyncPlayEvent) {
        #if os(tvOS)
        // The local Join sheet reports the original failure after its compensating Leave.
        if let compensatingAlbumJoinGroupID, case .rejected(let groupID, _) = event,
           groupID == compensatingAlbumJoinGroupID || groupID.isEmpty {
            return
        }
        #endif
        if let departure = playbackDeparture {
            if case .left(let groupID) = event, groupID == departure.groupID || groupID.isEmpty {
                playbackDeparture?.acknowledged = true
                return
            }
            if departure.acknowledged { return }
        }
        let previousGroup = group
        let previousQueue = queue
        switch event {
        case .joined(var joined):
            guard changingMembership || joined.id == group?.id else { return }
            if let recovery = pausedVideoRejoin {
                let needsConfirmedQueue = recovery.wasPlaying ? joined.state == .playing : joined.state == .paused
                if needsConfirmedQueue {
                    // Jellyfin parks the group in Waiting before it sends the authoritative queue.
                    pausedVideoRejoin?.joined = true
                } else {
                    pausedVideoRejoin = nil
                }
            }
            if isReconnecting || group?.id != joined.id {
                if joined.state == .playing || joined.state == .paused { joined.state = .waiting }
                if pausedVideoRejoin == nil {
                    if isReconnecting && joined.state == .waiting { readyPending = selection != nil }
                    startClockSync()
                }
            }
            membershipReceipt += 1
            state.receive(.joined(joined))
        case .left(let groupID) where groupID == group?.id || groupID.isEmpty:
            resetGroup()
        case .rejected(let groupID, let message) where groupID == group?.id || groupID.isEmpty
            || changingMembership || isReconnecting:
            error = message
            resetGroup()
        case .queue(let groupID, let queue) where groupID == group?.id:
            if let recovery = pausedVideoRejoin {
                guard recovery.joined, !pausedVideoHandoffBlocked else { return }
                if let pending = recovery.snapshot?.currentItem, pending.itemID != recovery.selection.item.itemID {
                    pausedVideoRejoin?.snapshot = queue
                    return
                }
                guard queue.reason == .newPlaylist, let current = queue.currentItem else { return }
                if !recovery.wasPlaying, !queue.isPlaying,
                   current.id != recovery.selection.item.id, current.itemID != recovery.selection.item.itemID {
                    pausedVideoRejoin?.snapshot = queue
                    return
                }
                if current.id == recovery.selection.item.id {
                    guard current == recovery.selection.item else { return }
                    if !queue.isPlaying {
                        state.receive(event)
                        pruneQueueTitles(using: queue)
                        pausedVideoRejoin?.snapshot = queue
                        return
                    }
                    readyPending = true
                }
                pausedVideoRejoin = nil
                startClockSync()
            }
            state.receive(event)
            pruneQueueTitles(using: queue)
            guard albumHandoffID == nil, queue.replaces(previousQueue) else { return }
            publishSelection(from: queue, groupID: groupID)
        case .state(let groupID, let status) where groupID == group?.id:
            state.receive(event)
            if status == .waiting && previousGroup?.state != .waiting {
                readyPending = true
            } else if status != .waiting {
                readyPending = false
            }
        case .command(let command):
            receive(command)
        default:
            state.receive(event)
        }
    }

    private func pruneQueueTitles(using queue: SyncPlayQueue) {
        let currentIDs = Set(queue.items.map(\.itemID))
        queueTitles = queueTitles.filter { currentIDs.contains($0.key) }
    }

    private func publishSelection(from queue: SyncPlayQueue, groupID: String, verifiedItem: MediaItem? = nil) {
        clearCommand()
        let next = queue.currentItem.map { SyncPlaySelection(item: $0, position: queue.startPosition) }
        if let next, let verifiedItem {
            verifiedSelectionItem = (next.id, verifiedItem)
        } else {
            verifiedSelectionItem = nil
        }
        selection = next
        // Selecting a new entry can take the server into Waiting without a StateUpdate.
        readyPending = selection != nil
        if readyPending { state.receive(.state(groupID: groupID, .waiting)) }
    }

    private func receive(_ command: SyncPlayCommand) {
        if let recovery = pausedVideoRejoin {
            let occurrence = recovery.snapshot?.currentItem?.id ?? recovery.selection.item.id
            guard recovery.joined, command.groupID == group?.id, command.playlistItemID == occurrence,
                  command.emittedAt >= (recovery.command?.emittedAt ?? .distantPast) else { return }
            if command.kind == .stop, let target = recovery.snapshot?.currentItem,
               target.itemID != recovery.selection.item.itemID {
                pausedVideoRejoin?.invalidatedByStop = true
            }
            pausedVideoRejoin?.command = command
            return
        }
        guard state.accepts(command), command != mostRecentCommand,
              command.emittedAt >= (mostRecentCommand?.emittedAt ?? .distantPast) else { return }
        mostRecentCommand = command
        syncPoint = nil
        drift.resetForSyncPoint()
        cancelDriftAdjustment()
        commandTimer?.cancel()
        commandTimer = nil
        commandToApply = command
        switch command.kind {
        case .stop:
            clearCommand()
            selection = nil
            state.receive(.state(groupID: command.groupID, .idle))
        case .pause:
            readyPending = group?.state == .waiting && readyPending
            applyPendingCommand()
        case .seek:
            readyPending = true
            applyPendingCommand()
        case .unpause:
            readyPending = false
            bufferingReported = false
            state.receive(.state(groupID: command.groupID, .playing))
            applyPendingCommand()
        }
    }

    private func clearCommand() {
        #if os(tvOS)
        tvMusicTransportAttempt = nil
        #endif
        commandTimer?.cancel()
        commandTimer = nil
        commandToApply = nil
        commandApplication = nil
        mostRecentCommand = nil
        readyPending = false
        bufferingReported = false
        syncPoint = nil
        drift = SyncPlayDriftCorrection()
        driftSeek = nil
        cancelDriftAdjustment()
    }

    private func applyPendingCommand() {
        guard let command = commandToApply, commandTimer == nil,
              let player = activePlayer, player.isReadyForSyncPlay,
              let activePlayerID, selection?.id == activePlayerID else { return }
        let delay = command.kind == .unpause ? command.delay(at: .now, serverOffset: clockSample?.offset ?? 0) : 0
        commandTimer = Task { [weak self, weak player] in
            do {
                if delay > 0 { try await Task.sleep(for: .seconds(min(delay, 30))) }
                try Task.checkCancellation()
            } catch {
                return
            }
            guard let self, let player, commandToApply == command, selection?.id == activePlayerID else { return }
            commandToApply = nil
            commandTimer = nil
            let previous = commandApplication
            let correcting = driftSeek
            commandApplication = Task { [weak self, weak player] in
                await previous?.value
                await correcting?.value
                guard let self, let player, mostRecentCommand == command, selection?.id == activePlayerID else { return }
                await player.applySyncPlay(command, serverOffset: clockSample?.offset ?? 0)
                if mostRecentCommand == command, selection?.id == activePlayerID {
                    commandApplication = nil
                    if command.kind == .unpause {
                        syncPoint = command
                        nextDriftCheck = ProcessInfo.processInfo.systemUptime + 2
                    }
                }
            }
        }
    }

    private func monitorBuffering(_ player: NativePlayerSession, selection: SyncPlaySelection) async {
        guard !isReconnecting, !pausedVideoHandoffBlocked, playbackDeparture == nil, commandToApply == nil, commandApplication == nil,
              driftSeek == nil, driftAdjustment == nil else { return }
        let playlistItemID = selection.item.id
        let waiting = player.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        let when = Date().addingTimeInterval(clockSample?.offset ?? 0)
        let position = player.navigationPosition
        if waiting, group?.state == .playing, !bufferingReported {
            bufferingReported = true
            do {
                _ = try await client.send(.buffering(playlistItemID, position: position, playing: true, when: when))
            } catch {
                bufferingReported = false
            }
        } else if !waiting, readyPending || bufferingReported {
            readyPending = false
            bufferingReported = false
            do {
                _ = try await client.send(.ready(playlistItemID, position: position,
                                                playing: player.player.rate > 0, when: when))
            } catch {
                if self.selection?.id == selection.id, group?.state == .waiting { readyPending = true }
            }
        }
    }

    private func correctDrift(_ player: NativePlayerSession, selection: SyncPlaySelection) {
        guard let syncPoint, group?.state == .playing, self.selection?.id == selection.id,
              !isReconnecting, !pausedVideoHandoffBlocked, playbackDeparture == nil, !bufferingReported, commandApplication == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let position = player.navigationPosition
        let rendering = player.player.timeControlStatus == .playing && driftSeek == nil
        drift.observe(now: now, position: position, playing: rendering)
        guard rendering, now >= nextDriftCheck, driftAdjustment == nil else { return }
        nextDriftCheck = now + 2
        let expected = syncPoint.targetPosition(at: .now, serverOffset: clockSample?.offset ?? 0)
        if let duration = player.navigationDuration, expected >= duration - 0.4 { return }
        #if os(tvOS)
        let allowsRate = false
        #else
        let allowsRate = true
        #endif
        let decision = drift.evaluate(now: now, position: position, expected: expected,
                                      clockJitter: clockJitter, allowsRate: allowsRate)
        switch decision {
        case .hold:
            break
        case .seek(let target):
            driftSeek = Task { [weak self, weak player] in
                await player?.seekFromNavigation(to: target)
                guard let self, self.selection?.id == selection.id else { return }
                driftSeek = nil
            }
        case .rate(let rate, let duration):
            player.player.rate = Float(rate)
            finishDriftAdjustment(after: duration, on: player, selection: selection)
        case .wait(let duration):
            player.player.pause()
            finishDriftAdjustment(after: duration, on: player, selection: selection)
        }
    }

    private func finishDriftAdjustment(after duration: TimeInterval, on player: NativePlayerSession, selection: SyncPlaySelection) {
        driftAdjustment = Task { [weak self, weak player] in
            do {
                try await Task.sleep(for: .seconds(duration))
            } catch {
                return
            }
            guard let self else { return }
            driftAdjustment = nil
            if self.selection?.id == selection.id, group?.state == .playing {
                player?.player.playImmediately(atRate: 1)
            }
        }
    }

    private func cancelDriftAdjustment() {
        driftAdjustment?.cancel()
        driftAdjustment = nil
        if let player = activePlayer?.player, player.rate > 0, player.rate != 1 { player.rate = 1 }
    }

    private func startClockSync() {
        clockSync?.cancel()
        let client = self.client
        clockSync = Task { [weak self] in
            var sampled: [SyncPlayTimeSample] = []
            while !Task.isCancelled {
                if let sample = try? await client.timeSample(), !Task.isCancelled {
                    sampled.append(sample)
                    if sampled.count > 6 { sampled.removeFirst() }
                    let best = sampled.min { $0.pingMilliseconds < $1.pingMilliseconds } ?? sample
                    self?.clockSample = best
                    let offsets = sampled.map(\.offset)
                    self?.clockJitter = (offsets.max() ?? 0) - (offsets.min() ?? 0)
                    _ = try? await client.send(.ping(best.pingMilliseconds))
                }
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    return
                }
            }
        }
    }
}

final class MediaServerSocketConnection: NSObject, URLSessionWebSocketDelegate, Sendable {
    private let connection = AsyncThrowingStream<Void, Error>.makeStream()

    func waitUntilOpen() async throws {
        let continuation = connection.continuation
        let timeout = Task {
            do {
                try await Task.sleep(for: .seconds(12))
                continuation.finish(throwing: URLError(.timedOut))
            } catch {}
        }
        defer { timeout.cancel() }
        var events = connection.stream.makeAsyncIterator()
        guard try await events.next() != nil else { throw URLError(.cannotConnectToHost) }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        connection.continuation.yield(())
        connection.continuation.finish()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        connection.continuation.finish(throwing: error ?? URLError(.networkConnectionLost))
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
