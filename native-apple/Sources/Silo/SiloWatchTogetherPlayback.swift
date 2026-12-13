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

    nonisolated let id = UUID()
    let epoch: Epoch
    let player = AVPlayer()
    private(set) var title = String(localized: "Watch Together")
    private(set) var status = String(localized: "Preparing Room Playback")
    private(set) var failure: String?

    @ObservationIgnored private let client: SiloWatchTogetherClient
    @ObservationIgnored private let send: @MainActor (SiloRoomPlaybackFrame) async throws -> Void
    @ObservationIgnored private var room: SiloWatchTogetherRoom
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var commanding: Task<Void, Never>?
    @ObservationIgnored private var reporting: Task<Void, Never>?
    @ObservationIgnored private var session: SiloPlaybackSession?
    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var requestedCommand: String?
    @ObservationIgnored private var applied: SiloRoomTransportCommand?
    @ObservationIgnored private var lastReport = Date.distantPast
    @ObservationIgnored private var lastSessionReport = Date.distantPast
    @ObservationIgnored private var stopped = false

    init(epoch: Epoch, room: SiloWatchTogetherRoom, client: SiloWatchTogetherClient,
         send: @escaping @MainActor (SiloRoomPlaybackFrame) async throws -> Void) {
        self.epoch = epoch
        self.room = room
        self.client = client
        self.send = send
    }

    deinit {
        opening?.cancel()
        commanding?.cancel()
        reporting?.cancel()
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
                    try? await lease.stop(playerSeconds: nil)
                    return
                }
                self.session = lease
                let id = try await lease.roomAttachmentID(forProfile: client.profile)
                guard !self.stopped, !Task.isCancelled else { return }
                self.sessionID = id
                self.title = title.title
                self.player.replaceCurrentItem(with: AVPlayerItem(url: lease.plan.url))
                self.status = String(localized: "Waiting for Room")
                try await self.send(.attach(id))
                self.beginReports()
            } catch is CancellationError {
                self?.stop()
            } catch {
                self?.fail(error)
            }
        }
    }

    func update(_ snapshot: SiloWatchTogetherRoom) {
        guard !stopped, Epoch(snapshot) == epoch else { return }
        room = snapshot
    }

    func receive(_ command: SiloRoomTransportCommand, clockOffset: TimeInterval) {
        guard !stopped, let sessionID, room.attachedSessionID == sessionID, command.selectionRevision == epoch.revision,
              command.sessionID == nil || command.sessionID == sessionID, command.id != requestedCommand,
              !command.id.isEmpty, command.position.isFinite, command.position >= 0, let executeAt = command.date else { return }
        requestedCommand = command.id
        applied = nil
        commanding?.cancel()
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

    func stop() {
        guard !stopped else { return }
        stopped = true
        opening?.cancel()
        commanding?.cancel()
        reporting?.cancel()
        player.cancelPendingPrerolls()
        player.pause()
        let position = player.currentTime().seconds
        player.replaceCurrentItem(with: nil)
        if let session {
            self.session = nil
            Task { try? await session.stop(playerSeconds: position, plan: session.plan) }
        }
    }

    private func apply(_ command: SiloRoomTransportCommand, executeAt: Date) async throws {
        guard !stopped, requestedCommand == command.id, let session, let item = player.currentItem else {
            throw CancellationError()
        }
        for _ in 0..<80 where item.status == .unknown {
            try await Task.sleep(for: .milliseconds(200))
        }
        guard !stopped, !Task.isCancelled, requestedCommand == command.id else { throw CancellationError() }
        guard item.status == .readyToPlay else { throw SiloClientError.playbackUnavailable }

        let playing = command.playbackState == .playing
        let late = playing ? max(0, -executeAt.timeIntervalSinceNow) : 0
        let target = command.position + late
        let playerTime = target - session.plan.timelineOffset
        guard playerTime.isFinite, playerTime >= 0,
              item.duration.seconds.isFinite, playerTime < item.duration.seconds else {
            throw SiloClientError.incompatibleStream
        }
        player.pause()
        let done = await player.seek(to: CMTime(seconds: playerTime, preferredTimescale: 600),
                                     toleranceBefore: .zero, toleranceAfter: .zero)
        guard !stopped, !Task.isCancelled, requestedCommand == command.id else { throw CancellationError() }
        guard done else { throw SiloClientError.playbackUnavailable }

        let buffered = await withCheckedContinuation { (reply: CheckedContinuation<Bool, Never>) in
            player.preroll(atRate: 1) { reply.resume(returning: $0) }
        }
        guard !stopped, !Task.isCancelled, requestedCommand == command.id else { throw CancellationError() }
        guard buffered, await client.isCurrent() else { throw SiloClientError.playbackUnavailable }

        applied = command
        if playing {
            status = String(localized: "Room Playback")
            player.play()
        } else {
            status = command.playbackState == .waiting ? String(localized: "Waiting for Room") : String(localized: "Room Paused")
        }
        try await report()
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
        guard !stopped, let session, let sessionID, let applied, applied.id == requestedCommand,
              room.attachedSessionID == sessionID, await client.isCurrent() else { return }
        let media = player.currentTime().seconds
        guard media.isFinite else { return }
        let position = session.plan.sourcePosition(media)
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
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: playback.player)
                .disabled(true)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .ignoresSafeArea()
            if let failure = playback.failure {
                ContentUnavailableView("Couldn’t Play the Room", systemImage: "exclamationmark.circle",
                                       description: Text(failure))
                    .environment(\.colorScheme, .dark)
            }
        }
        .safeAreaInset(edge: .top) {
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
                }
                Spacer()
            }
            .foregroundStyle(.white)
            .padding()
            .background(.black.opacity(0.72))
        }
    }
}
