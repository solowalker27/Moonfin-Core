import SwiftUI

extension EnvironmentValues {
    @Entry var siloWatchTogetherLobby: SiloWatchTogetherLobby? = nil
}

@MainActor @Observable
final class SiloWatchTogetherLobby {
    enum Connection: String {
        case connecting = "Connecting"
        case connected = "Connected"
        case disconnected = "Disconnected"
    }

    struct StageContext: Equatable, Identifiable {
        let room: UUID
        let generation: Int
        let revision: Int
        let socket: UUID
        var id: UUID { socket }
    }

    struct ResumeContext: Equatable {
        let stage: StageContext
        let selection: SiloWatchTogetherRoom.Selection
        let connectedIDs: Set<String>
    }

    struct ResumeChoice: Equatable {
        let context: ResumeContext
        let point: SiloWatchTogetherClient.ResumePoint
        var seconds: Double { point.seconds }
    }

    struct SuggestionContext: Equatable, Identifiable {
        let room: UUID
        let socket: UUID
        let role: SiloWatchTogetherRoom.Role
        var id: UUID { socket }
    }

    struct PickContext: Identifiable {
        let id: UUID
        let contentID: String
        let room: UUID
        let socket: UUID
        let generation: Int
        let revision: Int
    }

    struct RemovalDraft {
        let suggestion: SiloRoomSuggestion
        let context: SuggestionContext
        let generation: Int

        func matches(_ candidate: SiloRoomSuggestion) -> Bool {
            candidate.id == suggestion.id && candidate.contentID.utf8.elementsEqual(suggestion.contentID.utf8)
                && candidate.title == suggestion.title
        }
    }

    private struct PlaybackRecovery {
        let id = UUID()
        let playbackID: UUID
        let epoch: SiloWatchTogetherPlayback.Epoch
        let sessionID: String
        let role: SiloWatchTogetherRoom.Role

        func accepts(_ room: SiloWatchTogetherRoom) -> Bool {
            room.id == epoch.roomID && room.role == role && room.phase == .playing
                && room.selectionRevision == epoch.revision
                && room.selection?.matches(contentID: epoch.contentID, fileID: epoch.fileID) == true
                && (room.attachedSessionID == nil || room.attachedSessionID == sessionID)
        }
    }

    private struct CreationDraft {
        let id = UUID()
        let mode: SiloWatchTogetherRoom.SelectionMode
    }

    struct Notice {
        let title: String
        let message: String
    }

    let client: SiloWatchTogetherClient
    let features: SiloWatchTogetherClient.Features
    private(set) var room: SiloWatchTogetherRoom?
    private(set) var playback: SiloWatchTogetherPlayback?
    private(set) var connection = Connection.disconnected
    private(set) var busy = false
    private(set) var requestedReadiness: Bool?
    var notice: Notice?
    private(set) var suggestions: [SiloRoomSuggestion]?
    private(set) var suggestionFailure: String?
    private var unreconciledRemovalRoom: UUID?
    private var loadedResume: ResumeChoice?
    @ObservationIgnored private var resumeReadID: UUID?
    @ObservationIgnored private var suggestionScope: SuggestionContext?
    @ObservationIgnored private var suggestionReadID: UUID?
    @ObservationIgnored private var suggestionRead: Task<Void, Never>?
    private var releasingPlayback = false
    private var playbackReleaseFailed = false

    @ObservationIgnored private var access: SiloWatchTogetherClient.Access?
    @ObservationIgnored private var pendingCreation: CreationDraft?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var socket: SiloWatchTogetherSocket?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var playbackRecovery: PlaybackRecovery?
    @ObservationIgnored private var reconnectingPlayback: Task<Void, Never>?
    @ObservationIgnored private var socketID: UUID?
    @ObservationIgnored private var readinessID: UUID?
    @ObservationIgnored private var readinessTimeout: Task<Void, Never>?
    @ObservationIgnored private var dismissedPlayback: SiloWatchTogetherPlayback.Epoch?
    @ObservationIgnored private var manuallyStoppedEpoch: SiloWatchTogetherPlayback.Epoch?
    @ObservationIgnored private var hostStart: (room: UUID, selection: SiloWatchTogetherRoom.Selection, priorRevision: Int,
                                                acceptedRevision: Int?, resumeSeconds: Double?)?
    @ObservationIgnored private var clock = SiloRoomClock()

    init(client: SiloWatchTogetherClient, features: SiloWatchTogetherClient.Features) {
        self.client = client
        self.features = features
    }

    var stagingContext: StageContext? {
        guard features.stagedSelection, connection == .connected, let room, room.mayStage, let socketID else { return nil }
        return StageContext(room: room.id, generation: room.generation, revision: room.selectionRevision, socket: socketID)
    }

    var resumeContext: ResumeContext? {
        guard features.memberState, let stage = stagingContext, let room, room.id == access?.room.id,
              let selection = room.selection, selection.fileID?.isEmpty == false else { return nil }
        let connected = Set((room.members ?? []).filter(\.connected).map(\.id))
        guard !connected.isEmpty else { return nil }
        return ResumeContext(stage: stage, selection: selection, connectedIDs: connected)
    }

    var roomResume: ResumeChoice? {
        guard let loadedResume, loadedResume.context == resumeContext else { return nil }
        return loadedResume
    }

    var mayStartPlayback: Bool {
        !releasingPlayback && !playbackReleaseFailed && stagingContext != nil && room?.selection?.fileID?.isEmpty == false
    }

    var mayStopPlayback: Bool {
        features.stopPlayback && connection == .connected && room?.mayStopPlayback == true
    }

    var guestsMayPlayPause: Bool? { room?.guestControlPolicy.map { $0 == .guestPlayPause } }

    var maySetGuestPolicy: Bool {
        connection == .connected && room?.mayEnd == true && room?.phase != .ended && guestsMayPlayPause != nil
    }

    var suggestionContext: SuggestionContext? {
        guard connection == .connected, let room, room.phase == .lobby, room.selectionMode == .vote,
              room.id == access?.room.id, let socketID else { return nil }
        return SuggestionContext(room: room.id, socket: socketID, role: room.role)
    }

    var maySuggestMovie: Bool {
        suggestionContext?.role == .host && room?.mayEnd == true && suggestions != nil
    }

    var mayWriteSuggestions: Bool {
        guard let context = suggestionContext else { return false }
        return context.room != unreconciledRemovalRoom
    }

    func removalDraft(for suggestion: SiloRoomSuggestion) -> RemovalDraft? {
        guard let context = suggestionContext, context.role == .host, let room, room.mayEnd else { return nil }
        return RemovalDraft(suggestion: suggestion, context: context, generation: room.generation)
    }

    func pickContext(for suggestion: SiloRoomSuggestion) -> PickContext? {
        guard features.stagedSelection, features.votingRooms, let context = suggestionContext,
              context.role == .host, let room, room.mayEnd else { return nil }
        return PickContext(id: suggestion.id, contentID: suggestion.contentID, room: room.id, socket: context.socket,
                           generation: room.generation, revision: room.selectionRevision)
    }

    func isPicking(_ context: PickContext) -> Bool {
        guard connection == .connected, socketID == context.socket, let room,
              room.id == context.room, room.id == access?.room.id else { return false }
        return room.phase == .lobby && room.mayEnd
    }

    func canPick(_ context: PickContext) -> Bool {
        guard mayWriteSuggestions, isPicking(context), let room, room.selectionMode == .vote,
              room.generation == context.generation, room.selectionRevision == context.revision else { return false }
        return containsSuggestion(context, in: suggestions ?? [])
    }

    var ownReadiness: Bool? {
        guard features.lobbyReady, connection == .connected, let room, room.phase == .lobby else { return nil }
        return ownMember(in: room)?.isLobbyReady
    }

    deinit {
        readinessTimeout?.cancel()
        suggestionRead?.cancel()
        socket?.close()
        reading?.cancel()
        reconnectingPlayback?.cancel()
        operation?.cancel()
    }

    func create(mode: SiloWatchTogetherRoom.SelectionMode = .hostPick) {
        guard !busy, room == nil, mode == .hostPick || features.votingRooms else { return }
        let draft: CreationDraft
        if let pendingCreation, pendingCreation.mode == mode {
            draft = pendingCreation
        } else {
            draft = CreationDraft(mode: mode)
        }
        pendingCreation = draft
        run { [weak self, client] in
            let current = try await client.create(id: draft.id, mode: draft.mode)
            guard await client.isCurrent(), !Task.isCancelled else { return }
            self?.pendingCreation = nil
            try await self?.connect(current)
        }
    }

    func join(_ invitation: String) {
        guard !busy, room == nil else { return }
        run { [weak self, client] in
            let current = try await client.join(invitation)
            try Task.checkCancellation()
            self?.pendingCreation = nil
            try await self?.connect(current)
        }
    }

    func reconnect() {
        guard !busy, connection == .disconnected, playbackRecovery == nil, let access else { return }
        run { [weak self, client] in
            let current = try await client.renew(access)
            try Task.checkCancellation()
            try await self?.connect(current)
        }
    }

    func stage(title: SiloTitle, fileID: String, context: StageContext,
               isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws {
        guard !busy, stagingContext == context, let room, isCurrent() else { throw SiloWatchTogetherError.selectionChanged }
        busy = true
        defer { busy = false }
        try await commitStage(title: title, fileID: fileID, room: room, context: context, isCurrent: isCurrent)
    }

    private func commitStage(title: SiloTitle, fileID: String, room: SiloWatchTogetherRoom, context: StageContext,
                             isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws {
        let receipt = try await client.stage(title: title, fileID: fileID, in: room, isCurrent: { [weak self] in
            self?.stagingContext == context && self?.room?.selection == room.selection && isCurrent()
        })
        try Task.checkCancellation()
        guard await client.isCurrent(), isCurrent(), socketID == context.socket,
              let active = self.room, active.id == context.room, !Task.isCancelled else {
            throw CancellationError()
        }
        if receipt.room.generation >= active.generation {
            access = receipt
            if receipt.room.generation > active.generation {
                self.room = receipt.room
                clearReadiness()
            }
        }
        guard let actual = self.room, actual.phase == .lobby, actual.selectionRevision == context.revision,
              actual.selection?.matches(contentID: title.id, fileID: fileID) == true else {
            throw SiloWatchTogetherError.selectionChanged
        }
    }

    func pickSuggestion(_ context: PickContext, title: SiloTitle, fileID: String) async throws {
        guard !busy, canPick(context), let room, let access,
              title.id.utf8.elementsEqual(context.contentID.utf8) else { throw SiloWatchTogetherError.selectionChanged }
        busy = true
        defer { busy = false }
        let current: ServerAdministrationClient.CurrentScope = { [weak self] in self?.canPick(context) == true }

        let candidate = try await client.suggestionEditions(contentID: context.contentID)
        guard candidate.title.kind == title.kind, candidate.editions.contains(where: { $0.id.utf8.elementsEqual(fileID.utf8) }),
              current(), !Task.isCancelled else { throw SiloWatchTogetherError.selectionChanged }
        let proposals = try await client.suggestions(in: room, access: access, isCurrent: current)
        guard containsSuggestion(context, in: proposals) else { throw SiloWatchTogetherError.suggestionChanged }

        let receipt = try await client.switchToHostPicks(in: room, isCurrent: current)
        guard await client.isCurrent(), isPicking(context), let active = self.room, !Task.isCancelled else {
            throw CancellationError()
        }
        if receipt.room.generation > active.generation {
            self.access = receipt
            self.room = receipt.room
            clearReadiness()
            followRoom(receipt.room)
        }
        guard let stagedRoom = self.room, stagedRoom.generation == receipt.room.generation,
              stagedRoom.selection == nil, let stagingContext, stagingContext.revision == context.revision else {
            throw SiloWatchTogetherError.selectionChanged
        }
        self.access = receipt
        do {
            try await commitStage(title: candidate.title, fileID: fileID, room: stagedRoom, context: stagingContext,
                                  isCurrent: { [weak self] in self?.isPicking(context) == true })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if isPicking(context), self.room?.selectionMode == .hostPick {
                throw SiloWatchTogetherError.suggestionStageUnconfirmed
            }
            throw error
        }
    }

    private func containsSuggestion(_ context: PickContext, in proposals: [SiloRoomSuggestion]) -> Bool {
        proposals.contains { $0.id == context.id && $0.contentID.utf8.elementsEqual(context.contentID.utf8) }
    }

    func refreshResume(_ context: ResumeContext) async {
        _ = try? await readResume(context)
    }

    private func readResume(_ context: ResumeContext) async throws -> ResumeChoice? {
        guard context == resumeContext, let room, let access else { throw CancellationError() }
        let read = UUID()
        resumeReadID = read
        do {
            let point = try await client.resumePoint(in: room, access: access, connectedIDs: context.connectedIDs,
                                                     isCurrent: { [weak self] in self?.resumeContext == context })
            guard await client.isCurrent(), resumeContext == context, resumeReadID == read, !Task.isCancelled else {
                throw CancellationError()
            }
            let choice = point.map { ResumeChoice(context: context, point: $0) }
            loadedResume = choice
            return choice
        } catch {
            if await client.isCurrent(), resumeContext == context, resumeReadID == read, !Task.isCancelled {
                loadedResume = nil
            }
            throw error
        }
    }

    func startPlayback(resume: ResumeChoice? = nil) {
        guard !busy, mayStartPlayback, let context = stagingContext, let room, let selection = room.selection,
              resume == nil || roomResume == resume else { return }
        if resume == nil { hostStart = (room.id, selection, room.selectionRevision, nil, nil) }
        run { [weak self, client] in
            do {
                if let resume {
                    guard let self, try await self.readResume(resume.context) == resume else {
                        throw SiloWatchTogetherError.resumeChanged
                    }
                }
                let result = try await client.start(room, isCurrent: { [weak self] in
                    guard let self, self.stagingContext == context else { return false }
                    return resume == nil || self.roomResume == resume
                })
                guard let self, await client.isCurrent(), !Task.isCancelled, self.socketID == context.socket,
                      let observed = self.room, observed.id == context.room else { return }
                if result.room.generation >= observed.generation {
                    self.access = result
                    if result.room.generation > observed.generation {
                        self.room = result.room
                        self.clearReadiness()
                    }
                }
                guard let active = self.room, active.phase == .playing, active.selection == selection,
                      active.selectionRevision > room.selectionRevision else {
                    throw SiloWatchTogetherError.selectionChanged
                }
                if let resume {
                    guard context.revision < Int.max, result.room.selectionRevision == context.revision + 1,
                          active.selectionRevision == result.room.selectionRevision,
                          result.room.selection == selection, result.room.phase == .playing else {
                        throw SiloWatchTogetherError.resumeChanged
                    }
                    self.hostStart = (room.id, selection, context.revision, result.room.selectionRevision, resume.seconds)
                }
                self.followRoom(active)
            } catch {
                if self?.socketID == context.socket, self?.room?.phase != .playing { self?.hostStart = nil }
                throw error
            }
        }
    }

    func setGuestsMayPlayPause(_ allowed: Bool) {
        guard !busy, maySetGuestPolicy, let room, let socketID, let prior = room.guestControlPolicy else { return }
        let policy: SiloWatchTogetherRoom.GuestControlPolicy = allowed ? .guestPlayPause : .hostOnly
        guard prior != policy else { return }
        run { [weak self, client] in
            let result = try await client.setGuestPolicy(policy, in: room, isCurrent: { [weak self] in
                guard let self, self.socketID == socketID, self.maySetGuestPolicy, let observed = self.room else { return false }
                return observed.id == room.id && observed.guestControlPolicy == prior
            })
            guard await client.isCurrent(), !Task.isCancelled, let self, self.socketID == socketID,
                  let observed = self.room, observed.id == room.id, observed.role == .host else { return }
            guard result.room.generation >= observed.generation else { return }
            self.access = result
            if result.room.generation > observed.generation {
                self.room = result.room
                self.followRoom(result.room)
            }
        }
    }

    func refreshSuggestions() {
        guard let context = suggestionContext else { return }
        suggestionRead?.cancel()
        suggestionRead = Task { [weak self] in
            _ = try? await self?.loadSuggestions(in: context)
        }
    }

    func suggestMovie(_ draft: SiloWatchTogetherClient.SuggestionDraft, in context: SuggestionContext) async throws {
        guard suggestionContext == context, maySuggestMovie, mayWriteSuggestions, !busy,
              let room, let access, let suggestions else {
            throw CancellationError()
        }
        if let existing = suggestions.first(where: { $0.contentID.utf8.elementsEqual(draft.movie.id.utf8) }) {
            guard existing.id == draft.id else { throw SiloWatchTogetherError.suggestionChanged }
            return
        }
        try await client.suggest(draft, in: room, access: access, isCurrent: { [weak self] in
            self?.suggestionContext == context && self?.maySuggestMovie == true && self?.mayWriteSuggestions == true
        })
        let confirmed = try await loadSuggestions(in: context)
        guard confirmed.contains(where: { $0.id == draft.id && $0.contentID.utf8.elementsEqual(draft.movie.id.utf8) }) else {
            throw SiloWatchTogetherError.suggestionChanged
        }
    }

    func setVote(for suggestion: SiloRoomSuggestion, voted: Bool) {
        guard !busy, mayWriteSuggestions, let context = suggestionContext, let room, let access,
              let current = suggestions?.first(where: { $0.id == suggestion.id }),
              current.votedByMe == suggestion.votedByMe, current.votedByMe != voted else { return }
        run { [weak self, client] in
            try await client.vote(on: suggestion.id, voted: voted, in: room, access: access, isCurrent: { [weak self] in
                guard let self, self.suggestionContext == context else { return false }
                return self.suggestions?.first(where: { $0.id == suggestion.id })?.votedByMe == current.votedByMe
            })
            guard let self, await client.isCurrent(), self.suggestionContext == context, !Task.isCancelled else { return }
            let rows = try await self.loadSuggestions(in: context)
            guard rows.first(where: { $0.id == suggestion.id })?.votedByMe == voted else {
                throw SiloWatchTogetherError.voteUnconfirmed
            }
        }
    }

    func removeSuggestion(_ draft: RemovalDraft) {
        guard !busy, canRemove(draft), let room, let access else { return }
        run { [weak self, client] in
            let current: ServerAdministrationClient.CurrentScope = { [weak self] in self?.canRemove(draft) == true }
            let before = try await client.suggestions(in: room, access: access, isCurrent: current)
            guard let self, current(), !Task.isCancelled else { return }
            guard before.contains(where: draft.matches) else {
                self.refreshSuggestions()
                throw SiloWatchTogetherError.suggestionChanged
            }

            let writeFailure: Error?
            do {
                try await client.removeSuggestion(draft.suggestion.id, in: room, access: access, isCurrent: current)
                writeFailure = nil
            } catch {
                writeFailure = error
            }

            guard await client.isCurrent(), !Task.isCancelled, self.room?.id == room.id,
                  self.room?.role == room.role else { return }
            self.unreconciledRemovalRoom = room.id
            guard self.suggestionContext == draft.context else { return }
            let rows: [SiloRoomSuggestion]
            do {
                rows = try await self.loadSuggestions(in: draft.context)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw SiloWatchTogetherError.suggestionRemovalUnconfirmed
            }
            if rows.contains(where: { $0.id == draft.suggestion.id }) {
                throw writeFailure ?? SiloWatchTogetherError.suggestionRemovalUnconfirmed
            }
        }
    }

    private func canRemove(_ draft: RemovalDraft) -> Bool {
        guard mayWriteSuggestions, suggestionContext == draft.context, draft.context.role == .host,
              let room, room.mayEnd, room.generation == draft.generation else { return false }
        return suggestions?.contains(where: draft.matches) == true
    }

    func stopRoomPlayback() {
        guard !busy, mayStopPlayback, let room, let socketID else { return }
        manuallyStoppedEpoch = SiloWatchTogetherPlayback.Epoch(room)
        run { [weak self, client] in
            let result = try await client.stop(room, isCurrent: { [weak self] in
                guard let self, self.socketID == socketID, self.mayStopPlayback, let observed = self.room else { return false }
                return observed.id == room.id && observed.selectionRevision == room.selectionRevision
            })
            guard let self, !Task.isCancelled, self.socketID == socketID,
                  let observed = self.room, observed.id == room.id else { return }
            if result.room.generation >= observed.generation {
                self.access = result
                if result.room.generation > observed.generation {
                    self.room = result.room
                    if result.room.phase == .lobby {
                        self.hostStart = nil
                        self.clearReadiness()
                    }
                    self.followRoom(result.room)
                }
            }
            guard let actual = self.room, actual.phase == .lobby, actual.selectionRevision > room.selectionRevision else {
                throw SiloWatchTogetherError.stopUnconfirmed
            }
        }
    }

    func dismissPlayback(_ id: UUID) {
        guard let playback, playback.id == id else { return }
        dismissedPlayback = playback.epoch
        if playbackRecovery != nil {
            stopSocket()
        } else {
            stopPlayback()
        }
    }

    func toggleReadiness() {
        guard !busy, requestedReadiness == nil, let ready = ownReadiness,
              let room, let socket, let socketID else { return }

        let requested = !ready
        let request = UUID()
        requestedReadiness = requested
        readinessID = request
        run { [weak self, client] in
            do {
                guard try await client.features()?.lobbyReady == true, await client.isCurrent(),
                      let self, self.readinessID == request, self.socketID == socketID,
                      self.room?.id == room.id, self.room?.generation == room.generation,
                      self.room?.phase == .lobby, self.ownReadiness == ready, !Task.isCancelled else {
                    throw SiloWatchTogetherError.readinessUnavailable
                }
                try await socket.setLobbyReady(requested)
                if self.readinessID == request { self.waitForReadiness(request) }
            } catch {
                if self?.readinessID == request { self?.clearReadiness() }
                throw error
            }
        }
    }

    func end() {
        guard !busy, let room, room.mayEnd, room.id == access?.room.id else { return }
        run { [weak self, client] in
            try await client.end(room)
            self?.clearRoom()
        }
    }

    func leave() {
        guard !busy, room?.role == .guest else { return }
        clearRoom()
    }

    func retire() {
        operation?.cancel()
        operation = nil
        busy = false
        notice = nil
        pendingCreation = nil
        clearRoom()
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        busy = true
        operation = Task { [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.operation = nil
                    self?.busy = false
                }
            }
            do {
                try await work()
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                let title: String
                switch error {
                case SiloWatchTogetherError.unavailable: title = "Watch Together Unavailable"
                case SiloWatchTogetherError.invalidInvitation: title = "Invalid Invitation"
                default: title = "Watch Together Error"
                }
                self?.notice = Notice(title: title, message: error.localizedDescription)
            }
        }
    }

    private func connect(_ access: SiloWatchTogetherClient.Access, keepingPlayback: Bool = false) async throws {
        stopSocket(keepingPlayback: keepingPlayback)
        self.access = access
        room = access.room
        connection = .connecting
        let connected: SiloWatchTogetherSocket
        do {
            connected = try await client.connect(access)
        } catch {
            connection = .disconnected
            throw error
        }
        guard !Task.isCancelled else {
            connected.close()
            return
        }

        let id = UUID()
        socket = connected
        socketID = id
        reading = Task { [weak self, client] in
            while !Task.isCancelled {
                do {
                    let message = try await connected.receive()
                    guard !Task.isCancelled else { return }
                    guard await client.isCurrent() else {
                        self?.retire()
                        return
                    }
                    if let message, self?.receive(message, socketID: id) == false { return }
                    if self == nil {
                        connected.close()
                        return
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.socketFailed(id, closeCode: connected.closeCode)
                    return
                }
            }
        }
    }

    private func receive(_ event: SiloWatchTogetherSocket.Message, socketID expected: UUID) -> Bool {
        guard socketID == expected, let room else { return false }
        switch event.type {
        case "snapshot":
            guard let snapshot = event.room, snapshot.id == room.id, snapshot.role == room.role,
                  snapshot.generation >= room.generation else { return true }
            if snapshot.phase == .ended { return departed("Silo ended this room.") }
            if let recovery = playbackRecovery, !recovery.accepts(snapshot) {
                roomChangedDuringRecovery(snapshot)
                return false
            }
            let canCorrelateEnd = canCorrelateEpisodeEnd(from: room, to: snapshot)
            if room.phase == .playing && snapshot.phase != .playing {
                hostStart = nil
                manuallyStoppedEpoch = nil
            }
            self.room = snapshot
            let own = ownMember(in: snapshot)
            connection = own == nil ? .connecting : .connected
            if own != nil, let recovery = playbackRecovery, let playback, playback.id == recovery.playbackID,
               playback.reattachAfterReconnect(snapshot, sessionID: recovery.sessionID), let socket {
                let timestamp = clock.request()
                Task { try? await socket.sendPlayback(.ping(timestamp)) }
            }
            if let waiting = requestedReadiness,
               snapshot.generation != room.generation || snapshot.phase != .lobby || own?.isLobbyReady == waiting {
                clearReadiness()
            }
            followRoom(snapshot, correlatingEpisodeEnd: canCorrelateEnd)
        case "suggestions_update":
            refreshSuggestions()
        case "transport_command":
            if let command = event.command { playback?.receive(command, clockOffset: clock.offset) }
        case "pong":
            clock.receive(clientSent: event.clientSent, serverReceived: event.serverReceived, serverSent: event.serverSent)
        case "room_closed":
            return departed("Silo ended this room.")
        case "removed":
            return departed("Silo removed this profile from the room.")
        case "connection_replaced":
            return departed("This profile joined the room on another device.")
        case "error" where event.code == "not_found" || event.code == "gone":
            return departed("Silo could no longer find this room.")
        case "error" where requestedReadiness != nil:
            readinessFailed()
        case "error":
            playback?.rejectTransport()
        default:
            break
        }
        return true
    }

    private func canCorrelateEpisodeEnd(from prior: SiloWatchTogetherRoom, to lobby: SiloWatchTogetherRoom) -> Bool {
        guard prior.role == .host, lobby.mayStage, lobby.playback == .idle,
              let previous = SiloWatchTogetherPlayback.Epoch(prior), let playback, playback.epoch == previous,
              manuallyStoppedEpoch != previous, prior.selectionRevision < Int.max,
              lobby.selectionRevision == prior.selectionRevision + 1, lobby.generation > prior.generation,
              lobby.selection?.matches(contentID: previous.contentID, fileID: previous.fileID) == true else { return false }
        return playback.canCorrelateEpisodeEnd
    }

    private func followRoom(_ room: SiloWatchTogetherRoom, correlatingEpisodeEnd: Bool = false) {
        let scope = suggestionContext
        if scope != suggestionScope {
            clearSuggestions()
            suggestionScope = scope
            if scope != nil { refreshSuggestions() }
        }
        followRoomPlayback(room, correlatingEpisodeEnd: correlatingEpisodeEnd)
    }

    private func loadSuggestions(in context: SuggestionContext) async throws -> [SiloRoomSuggestion] {
        guard let room, let access, suggestionContext == context, !Task.isCancelled else { throw CancellationError() }
        let read = UUID()
        let reconcilesRemoval = unreconciledRemovalRoom == context.room
        suggestionReadID = read
        suggestionFailure = nil
        do {
            let result = try await client.suggestions(in: room, access: access, isCurrent: { [weak self] in
                self?.suggestionContext == context
            })
            guard await client.isCurrent(), suggestionContext == context, !Task.isCancelled else { throw CancellationError() }
            if suggestionReadID == read {
                suggestions = result
                if reconcilesRemoval { unreconciledRemovalRoom = nil }
            }
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if suggestionReadID == read, suggestionContext == context, !Task.isCancelled {
                suggestionFailure = error.localizedDescription
            }
            throw error
        }
    }

    private func clearSuggestions() {
        suggestionRead?.cancel()
        suggestionRead = nil
        suggestionReadID = nil
        suggestionScope = nil
        suggestions = nil
        suggestionFailure = nil
    }

    private func followRoomPlayback(_ room: SiloWatchTogetherRoom, correlatingEpisodeEnd: Bool) {
        if let recovery = playbackRecovery, connection != .connected,
           recovery.accepts(room), playback?.id == recovery.playbackID { return }
        guard connection == .connected, let epoch = SiloWatchTogetherPlayback.Epoch(room), socketID != nil else {
            if room.phase != .playing { dismissedPlayback = nil }
            stopPlayback(episodeEndContext: correlatingEpisodeEnd ? stagingContext : nil)
            return
        }
        if room.role == .host {
            guard let hostStart, hostStart.room == room.id, hostStart.selection == room.selection,
                  room.selectionRevision > hostStart.priorRevision,
                  hostStart.acceptedRevision == nil || hostStart.acceptedRevision == room.selectionRevision else {
                stopPlayback()
                return
            }
            self.hostStart?.acceptedRevision = room.selectionRevision
        }
        if let playback, playback.epoch == epoch {
            playback.update(room)
            return
        }
        stopPlayback()
        guard !releasingPlayback, !playbackReleaseFailed, dismissedPlayback != epoch else { return }

        let initialResume = room.role == .host ? hostStart?.resumeSeconds : nil
        let playbackID = UUID()
        let player = SiloWatchTogetherPlayback(id: playbackID, epoch: epoch, room: room, client: client,
                                               initialResume: initialResume) { [weak self] frame in
            guard let self, self.playback?.id == playbackID, let socketID = self.socketID, let socket = self.socket,
                  self.room.flatMap(SiloWatchTogetherPlayback.Epoch.init) == epoch,
                  self.connection == .connected, await self.client.isCurrent(),
                  self.socketID == socketID, self.playback?.id == playbackID,
                  self.room.flatMap(SiloWatchTogetherPlayback.Epoch.init) == epoch,
                  !Task.isCancelled else { throw CancellationError() }
            if case .transport(let action, let position, _) = frame,
               self.playback?.maySendTransport(action, at: position) != true {
                throw CancellationError()
            }
            try await socket.sendPlayback(frame)
        }
        playback = player
        if let socket {
            let timestamp = clock.request()
            Task { try? await socket.sendPlayback(.ping(timestamp)) }
        }
        player.begin()
    }

    private func stopPlayback(episodeEndContext: StageContext? = nil) {
        guard let playback else { return }
        self.playback = nil
        releasingPlayback = true
        let release = playback.stop(preservingEpisodeEnd: episodeEndContext != nil)
        Task { [weak self] in
            let confirmed = await release.value
            guard let self else { return }
            self.releasingPlayback = false
            guard confirmed else {
                self.playbackReleaseFailed = true
                if self.room != nil {
                    self.notice = Notice(title: "Watch Together",
                                         message: String(localized: "Silo couldn’t confirm that this playback session closed."))
                }
                return
            }
            if let room = self.room { self.followRoom(room) }
            if let context = episodeEndContext, playback.reachedEpisodeEnd {
                self.stageEpisodeSuccessor(after: playback.epoch, in: context)
            }
        }
    }

    private func stageEpisodeSuccessor(after previous: SiloWatchTogetherPlayback.Epoch, in context: StageContext) {
        guard !busy, stagingContext == context, let room,
              room.selection?.matches(contentID: previous.contentID, fileID: previous.fileID) == true else { return }
        run { [weak self, client] in
            guard await client.isCurrent(), self?.stagingContext == context, !Task.isCancelled,
                  let next = try await client.successor(to: previous.contentID),
                  await client.isCurrent(), let self, self.stagingContext == context, !Task.isCancelled,
                  self.room?.selection?.matches(contentID: previous.contentID, fileID: previous.fileID) == true else { return }
            try await self.commitStage(title: next.title, fileID: next.fileID, room: room, context: context, isCurrent: { true })
        }
    }

    private func ownMember(in snapshot: SiloWatchTogetherRoom) -> SiloWatchTogetherRoom.Member? {
        snapshot.members?.first {
            $0.isSelf && $0.connected && $0.id.utf8.elementsEqual(client.profile.id.utf8)
        }
    }

    private func waitForReadiness(_ request: UUID) {
        readinessTimeout = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(8))
                guard self?.readinessID == request else { return }
                self?.readinessFailed()
            } catch is CancellationError {
            } catch {}
        }
    }

    private func readinessFailed() {
        clearReadiness()
        notice = Notice(title: String(localized: "Watch Together Error"),
                        message: SiloWatchTogetherError.readinessUnavailable.localizedDescription)
    }

    private func clearReadiness() {
        readinessTimeout?.cancel()
        readinessTimeout = nil
        readinessID = nil
        requestedReadiness = nil
    }

    private func departed(_ message: String) -> Bool {
        clearRoom()
        notice = Notice(title: "Room Disconnected", message: message)
        return false
    }

    private func socketFailed(_ id: UUID, closeCode: Int) {
        guard socketID == id else { return }
        if [4001, 4002, 1002, 1003, 1007, 1008, 1009].contains(closeCode) {
            _ = departed(String(localized: "Silo could no longer verify this room membership."))
            return
        }
        guard let playback, let room, let access, access.room.id == room.id, access.room.role == room.role,
              let sessionID = playback.suspendForReconnect() else {
            stopSocket()
            return
        }
        stopSocket(keepingPlayback: true)
        connection = .connecting
        guard playbackRecovery == nil else { return }
        let recovery = PlaybackRecovery(playbackID: playback.id, epoch: playback.epoch, sessionID: sessionID, role: room.role)
        playbackRecovery = recovery
        reconnectingPlayback = Task { [weak self, client] in
            for delay in [500, 1_000, 2_000, 5_000] {
                do {
                    try await Task.sleep(for: .milliseconds(delay))
                    guard let self, self.playbackRecovery?.id == recovery.id, self.playback?.id == recovery.playbackID else { return }
                    guard await client.isCurrent(), !Task.isCancelled else {
                        if !Task.isCancelled { self.retire() }
                        return
                    }
                    let renewed = try await client.renew(access)
                    guard await client.isCurrent(), !Task.isCancelled else {
                        if !Task.isCancelled { self.retire() }
                        return
                    }
                    guard self.playbackRecovery?.id == recovery.id, self.playback?.id == recovery.playbackID else { return }
                    guard recovery.accepts(renewed.room), renewed.room.generation >= (self.room?.generation ?? 0) else {
                        self.access = renewed
                        self.roomChangedDuringRecovery(renewed.room)
                        return
                    }
                    try await self.connect(renewed, keepingPlayback: true)
                    for _ in 0..<50 {
                        try await Task.sleep(for: .milliseconds(100))
                        guard self.playbackRecovery?.id == recovery.id else { return }
                        if self.connection == .connected, self.playback?.isRecoveringConnection == false {
                            self.playbackRecovery = nil
                            self.reconnectingPlayback = nil
                            return
                        }
                        if self.socketID == nil { break }
                    }
                    guard self.playbackRecovery?.id == recovery.id else { return }
                    guard self.playback?.suspendForReconnect() == recovery.sessionID else { break }
                    self.stopSocket(keepingPlayback: true)
                    self.connection = .connecting
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, self?.playbackRecovery?.id == recovery.id else { return }
                    let refused = switch error {
                    case SiloClientError.http(let status): (400..<500).contains(status)
                    case SiloClientError.invalidResponse, SiloClientError.signedOut, SiloClientError.profileRequired,
                         SiloClientError.pinRequired: true
                    default: false
                    }
                    if refused {
                        _ = self?.departed(String(localized: "Silo could no longer verify this room membership."))
                        return
                    }
                    self?.connection = .connecting
                }
            }
            guard !Task.isCancelled, let self, self.playbackRecovery?.id == recovery.id else { return }
            self.stopSocket()
            self.notice = Notice(title: String(localized: "Room Disconnected"),
                                 message: String(localized: "Silo couldn’t reconnect this playback session."))
        }
    }

    private func roomChangedDuringRecovery(_ snapshot: SiloWatchTogetherRoom) {
        if snapshot.id == room?.id, snapshot.generation >= (room?.generation ?? 0) { room = snapshot }
        hostStart = nil
        stopSocket()
        notice = Notice(title: String(localized: "Room Disconnected"),
                        message: String(localized: "The room’s playback changed while reconnecting. Open the lobby to review it."))
    }

    private func clearRoom() {
        stopSocket()
        unreconciledRemovalRoom = nil
        dismissedPlayback = nil
        manuallyStoppedEpoch = nil
        hostStart = nil
        access = nil
        room = nil
    }

    private func stopSocket(keepingPlayback: Bool = false) {
        clearReadiness()
        clearSuggestions()
        if !keepingPlayback {
            playbackRecovery = nil
            reconnectingPlayback?.cancel()
            reconnectingPlayback = nil
            stopPlayback()
        }
        clock = SiloRoomClock()
        socketID = nil
        socket?.close()
        socket = nil
        reading?.cancel()
        reading = nil
        connection = .disconnected
    }
}

struct SiloWatchTogetherLobbyView: View {
    @Bindable var lobby: SiloWatchTogetherLobby
    @Environment(\.dismiss) private var dismiss
    @State private var invitation = ""
    @State private var confirmsEnd = false
    @State private var confirmsPlayback = false
    @State private var confirmsResume: SiloWatchTogetherLobby.ResumeChoice?
    @State private var creationMode = SiloWatchTogetherRoom.SelectionMode.hostPick
    @State private var proposingIn: SiloWatchTogetherLobby.SuggestionContext?
    @State private var picking: SiloWatchTogetherLobby.PickContext?
    @State private var removal: SiloWatchTogetherLobby.RemovalDraft?
    @State private var stagedLabel: (selection: SiloWatchTogetherRoom.Selection, title: String)?
    @FocusState private var editingInvitation: Bool

    var body: some View {
        NavigationStack {
            Form {
                if let room = lobby.room {
                    currentRoom(room)
                } else {
                    Section {
                        if lobby.features.votingRooms {
                            Picker("Selection Mode", selection: $creationMode) {
                                Text("Host Picks").tag(SiloWatchTogetherRoom.SelectionMode.hostPick)
                                Text("Vote on Movies").tag(SiloWatchTogetherRoom.SelectionMode.vote)
                            }
                            .pickerStyle(.menu)
                            .accessibilityIdentifier("silo.watchTogether.create.mode")
                        }
                        Button("Create Room", systemImage: "plus") { lobby.create(mode: creationMode) }
                            .accessibilityIdentifier("silo.watchTogether.create")
                    }
                    Section {
                        TextField("Room Code or Invitation", text: $invitation)
                            .focused($editingInvitation)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("silo.watchTogether.code")
                        Button("Join Room", systemImage: "person.badge.plus") {
                            editingInvitation = false
                            lobby.join(invitation)
                        }
                        .disabled(invitation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("silo.watchTogether.join")
                    }
                    .disabled(lobby.busy)
                }
                if lobby.busy { ProgressView() }
            }
            .navigationTitle("Watch Together")
            .sheet(item: $proposingIn) { context in
                SiloWatchTogetherSuggestMovieView(lobby: lobby, context: context)
            }
            .sheet(item: $picking) { context in
                SiloWatchTogetherPickSuggestionView(lobby: lobby, context: context)
            }
            .task(id: lobby.resumeContext) {
                if let context = lobby.resumeContext { await lobby.refreshResume(context) }
            }
            .task(id: lobby.room?.selection) {
                guard let selection = lobby.room?.selection else { return }
                let label = try? await lobby.client.selectionLabel(selection)
                guard !Task.isCancelled, lobby.room?.selection == selection else { return }
                stagedLabel = (selection, label ?? String(localized: "Staged Title Unavailable"))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Start Room Playback?", isPresented: $confirmsPlayback) {
                Button("Start") { lobby.startPlayback() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Start the staged edition for the room.")
            }
            .alert("Resume Room Playback?", isPresented: Binding(
                get: { confirmsResume != nil }, set: { if !$0 { confirmsResume = nil } }
            ), presenting: confirmsResume) { choice in
                Button("Resume") { lobby.startPlayback(resume: choice) }
                Button("Cancel", role: .cancel) {}
            } message: { choice in
                if choice.point.unseenCount == 1 {
                    Text("One room member hasn’t started this title.")
                } else if choice.point.unseenCount > 1 {
                    Text("\(choice.point.unseenCount) room members haven’t started this title.")
                }
            }
            .alert("Remove Suggestion?", isPresented: Binding(
                get: { removal != nil }, set: { if !$0 { removal = nil } }
            ), presenting: removal) { draft in
                Button("Remove Suggestion", role: .destructive) { lobby.removeSuggestion(draft) }
                Button("Cancel", role: .cancel) {}
            } message: { draft in
                Text(draft.suggestion.title)
            }
            .alert("End Room?", isPresented: $confirmsEnd) {
                Button("End Room", role: .destructive) { lobby.end() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("End this room for everyone.")
            }
            .alert(lobby.notice?.title ?? "", isPresented: Binding(
                get: { lobby.notice != nil }, set: { if !$0 { lobby.notice = nil } }
            )) {
                Button("OK", role: .cancel) { lobby.notice = nil }
            } message: {
                Text(lobby.notice?.message ?? "")
            }
        }
    }

    @ViewBuilder private func currentRoom(_ room: SiloWatchTogetherRoom) -> some View {
        Section {
            LabeledContent("Room Status") { Text(room.status) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Room Status")
                .accessibilityValue(Text(room.status))
                .accessibilityIdentifier("silo.watchTogether.status")
            LabeledContent("Connection") { Text(lobby.connection.rawValue) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Connection")
                .accessibilityValue(Text(lobby.connection.rawValue))
                .accessibilityIdentifier("silo.watchTogether.connection")
            LabeledContent("Room Code") { Text(room.code).monospaced() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Room Code")
                .accessibilityValue(Text(room.code))
                .accessibilityIdentifier("silo.watchTogether.roomCode")
            if let selection = room.selection {
                let label = stagedLabel?.selection == selection
                    ? stagedLabel?.title ?? String(localized: "Staged Title Unavailable")
                    : String(localized: "Loading Staged Title…")
                LabeledContent("Staged Title") { Text(label) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Staged Title")
                    .accessibilityValue(Text(label))
                    .accessibilityIdentifier("silo.watchTogether.selection")
            }
            #if os(iOS)
            if let invitation = lobby.client.inviteURL(for: room) {
                ShareLink(item: invitation) {
                    Label("Share Invitation", systemImage: "square.and.arrow.up")
                }
            }
            #endif
        }

        if let members = room.members, !members.isEmpty {
            Section("Members") {
                ForEach(members) { member in
                    LabeledContent {
                        if member.isHost { Text("Host") }
                        if !member.connected {
                            Text("Disconnected")
                        } else if lobby.features.lobbyReady && room.phase == .lobby {
                            Text(member.isLobbyReady ? "Ready" : "Not Ready")
                        }
                    } label: {
                        Text(member.name)
                    }
                }
            }
        }

        if let context = lobby.suggestionContext {
            Section("Suggestions") {
                if lobby.maySuggestMovie {
                    Button("Suggest Movie", systemImage: "plus") { proposingIn = context }
                        .disabled(lobby.busy || !lobby.mayWriteSuggestions)
                        .accessibilityIdentifier("silo.watchTogether.suggest")
                }
                if let suggestions = lobby.suggestions {
                    if suggestions.isEmpty { Text("No movies suggested yet").foregroundStyle(.secondary) }
                    ForEach(suggestions) { suggestion in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(suggestion.title)
                                if let subtitle = suggestion.subtitle, !subtitle.isEmpty {
                                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if suggestion.voteCount == 1 { Text("1 vote").foregroundStyle(.secondary) }
                            else if suggestion.voteCount > 1 { Text("\(suggestion.voteCount) votes").foregroundStyle(.secondary) }
                            Button(suggestion.votedByMe ? "Remove Vote" : "Vote",
                                   systemImage: suggestion.votedByMe ? "hand.thumbsup.fill" : "hand.thumbsup") {
                                lobby.setVote(for: suggestion, voted: !suggestion.votedByMe)
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .disabled(lobby.busy || !lobby.mayWriteSuggestions)
                            .accessibilityIdentifier("silo.watchTogether.vote.\(suggestion.id.uuidString.lowercased())")
                            if let choice = lobby.pickContext(for: suggestion) {
                                Button("Choose for Room", systemImage: "checkmark.circle") { picking = choice }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                                    .disabled(lobby.busy || !lobby.mayWriteSuggestions)
                                    .accessibilityIdentifier("silo.watchTogether.pick.\(suggestion.id.uuidString.lowercased())")
                            }
                            if let draft = lobby.removalDraft(for: suggestion) {
                                Button("Remove Suggestion", systemImage: "trash", role: .destructive) { removal = draft }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                                    .disabled(lobby.busy || !lobby.mayWriteSuggestions)
                                    .accessibilityIdentifier("silo.watchTogether.remove.\(suggestion.id.uuidString.lowercased())")
                            }
                        }
                    }
                } else if lobby.suggestionFailure == nil {
                    ProgressView()
                }
                if let failure = lobby.suggestionFailure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Retry", action: lobby.refreshSuggestions)
                }
            }
        }

        Section {
            if let ready = lobby.ownReadiness {
                Button(ready ? "Mark Not Ready" : "Mark Ready", systemImage: ready ? "checkmark.circle.fill" : "checkmark.circle") {
                    lobby.toggleReadiness()
                }
                .disabled(lobby.requestedReadiness != nil)
                .accessibilityIdentifier("silo.watchTogether.ready")
            }
            if lobby.mayStartPlayback {
                if let choice = lobby.roomResume {
                    let elapsed = Duration.seconds(choice.seconds).formatted(.time(pattern: .hourMinuteSecond))
                    Button("Resume at \(elapsed)", systemImage: "play.fill") { confirmsResume = choice }
                        .accessibilityIdentifier("silo.watchTogether.resume")
                    Button("Start from Beginning", systemImage: "backward.end") { confirmsPlayback = true }
                        .accessibilityIdentifier("silo.watchTogether.start")
                } else {
                    Button("Start Room Playback", systemImage: "play.fill") { confirmsPlayback = true }
                        .accessibilityIdentifier("silo.watchTogether.start")
                }
            } else if lobby.mayStopPlayback {
                Button("Back to Lobby", systemImage: "stop.fill") { lobby.stopRoomPlayback() }
                    .accessibilityIdentifier("silo.watchTogether.stop")
            }
            if lobby.maySetGuestPolicy, let allowed = lobby.guestsMayPlayPause {
                Toggle("Guests can play and pause", isOn: Binding(
                    get: { lobby.guestsMayPlayPause ?? allowed }, set: { lobby.setGuestsMayPlayPause($0) }
                ))
                .accessibilityIdentifier("silo.watchTogether.guestPolicy")
            }
            if lobby.connection == .disconnected {
                Button("Reconnect", systemImage: "arrow.clockwise") { lobby.reconnect() }
            }
            if room.mayEnd {
                Button("End Room", systemImage: "xmark.circle", role: .destructive) { confirmsEnd = true }
                    .accessibilityIdentifier("silo.watchTogether.end")
            } else if room.role == .guest {
                Button("Leave Room", systemImage: "rectangle.portrait.and.arrow.right") { lobby.leave() }
                    .accessibilityIdentifier("silo.watchTogether.leave")
            }
        }
        .disabled(lobby.busy)
    }
}

private struct SiloWatchTogetherPickSuggestionView: View {
    let lobby: SiloWatchTogetherLobby
    let context: SiloWatchTogetherLobby.PickContext
    @Environment(\.dismiss) private var dismiss
    @State private var choices: (title: SiloTitle, editions: [SiloFileVersion])?
    @State private var failure: String?

    var body: some View {
        Group {
            if let choices {
                SiloWatchTogetherStageView(title: choices.title, editions: choices.editions,
                                           message: "Staging this suggestion switches the lobby to Host Picks.",
                                           isCurrent: { lobby.isPicking(context) }, canStage: { lobby.canPick(context) }) { fileID in
                    try await lobby.pickSuggestion(context, title: choices.title, fileID: fileID)
                }
            } else {
                NavigationStack {
                    Form {
                        if let failure {
                            Text(failure)
                        } else {
                            ProgressView()
                        }
                    }
                    .navigationTitle("Stage in Watch Together")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { dismiss() }
                        }
                    }
                }
            }
        }
        .task {
            do {
                guard lobby.canPick(context) else { throw SiloWatchTogetherError.selectionChanged }
                let resolved = try await lobby.client.suggestionEditions(contentID: context.contentID)
                guard !Task.isCancelled, lobby.canPick(context) else { throw SiloWatchTogetherError.selectionChanged }
                choices = resolved
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

struct SiloWatchTogetherStageView: View {
    let title: SiloTitle
    let editions: [SiloFileVersion]
    let message: LocalizedStringKey?
    let isCurrent: ServerAdministrationClient.CurrentScope
    let canStage: ServerAdministrationClient.CurrentScope
    let submit: @MainActor (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choice: String?
    @State private var work: Task<Void, Never>?
    @State private var failure: String?

    init(lobby: SiloWatchTogetherLobby, title: SiloTitle, editions: [SiloFileVersion], preferred: String?,
         context: SiloWatchTogetherLobby.StageContext, isCurrent: @escaping ServerAdministrationClient.CurrentScope) {
        self.init(title: title, editions: editions, preferred: preferred, isCurrent: isCurrent) { fileID in
            try await lobby.stage(title: title, fileID: fileID, context: context, isCurrent: isCurrent)
        }
    }

    init(title: SiloTitle, editions: [SiloFileVersion], preferred: String? = nil, message: LocalizedStringKey? = nil,
         isCurrent: @escaping ServerAdministrationClient.CurrentScope,
         canStage: ServerAdministrationClient.CurrentScope? = nil, submit: @escaping @MainActor (String) async throws -> Void) {
        self.title = title
        self.editions = editions
        self.message = message
        self.isCurrent = isCurrent
        self.canStage = canStage ?? isCurrent
        self.submit = submit
        _choice = State(initialValue: editions.first(where: { $0.id == preferred })?.id ?? editions.first?.id)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Edition", selection: $choice) {
                        ForEach(Array(editions.enumerated()), id: \.element.id) { index, edition in
                            Text(edition.displayName ?? String(localized: "Version \(index + 1)")).tag(Optional(edition.id))
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("silo.watchTogether.stage.edition")
                    .disabled(work != nil)
                } header: { Text(title.title) }
                Section {
                    if work != nil { ProgressView("Staging Title…") }
                    Button("Stage Title", action: stage)
                        .accessibilityIdentifier("silo.watchTogether.stage.confirm")
                        .disabled(choice == nil || work != nil || !canStage())
                } footer: {
                    if let message { Text(message) }
                }
            }
            .navigationTitle("Stage in Watch Together")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(work != nil)
                }
            }
            .alert("Couldn’t Stage Title", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("OK", role: .cancel) {
                    failure = nil
                    if !canStage() { dismiss() }
                }
            } message: { Text(failure ?? "") }
        }
        .interactiveDismissDisabled(work != nil)
        .onDisappear { work?.cancel() }
    }

    private func stage() {
        guard work == nil, let choice, canStage() else { return }
        work = Task {
            defer { work = nil }
            do {
                try await submit(choice)
                if !Task.isCancelled && isCurrent() { dismiss() }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled && isCurrent() { failure = error.localizedDescription }
            }
        }
    }
}

struct SiloWatchTogetherSuggestMovieView: View {
    let lobby: SiloWatchTogetherLobby
    let context: SiloWatchTogetherLobby.SuggestionContext
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var titles: [SiloTitle] = []
    @State private var draft: SiloWatchTogetherClient.SuggestionDraft?
    @State private var searching = false
    @State private var searchFailure: String?
    @State private var submission: Task<Void, Never>?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                if searching { ProgressView() }
                if let searchFailure { Text(searchFailure).foregroundStyle(.secondary) }
                ForEach(titles.filter { !alreadySuggested.contains($0.id) }) { movie in
                    Button {
                        draft = .init(movie: movie)
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(movie.title)
                                if let year = movie.year { Text(String(year)).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if draft?.movie.id == movie.id {
                                Image(systemName: "checkmark").accessibilityLabel("Selected")
                            }
                        }
                    }
                    .accessibilityIdentifier("silo.watchTogether.suggest.movie.\(movie.id)")
                    .disabled(submission != nil)
                }
                if draft != nil {
                    Section {
                        Button("Suggest", action: submit)
                            .accessibilityIdentifier("silo.watchTogether.suggest.confirm")
                            .disabled(submission != nil || !isCurrent)
                    }
                }
            }
            .navigationTitle("Suggest Movie")
            .searchable(text: $search, prompt: "Search Movies")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(submission != nil)
                }
            }
            .task(id: term) { await findMovies(term) }
            .alert("Couldn’t Suggest Movie", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("OK", role: .cancel) { failure = nil }
            } message: { Text(failure ?? "") }
        }
        .interactiveDismissDisabled(submission != nil)
        .onChange(of: lobby.suggestionContext) { _, active in if active != context { dismiss() } }
        .onDisappear { submission?.cancel() }
    }

    private var alreadySuggested: Set<String> { Set((lobby.suggestions ?? []).map(\.contentID)) }
    private var term: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isCurrent: Bool { lobby.suggestionContext == context && lobby.maySuggestMovie && lobby.mayWriteSuggestions }

    private func findMovies(_ text: String) async {
        guard isCurrent else { return }
        titles = []
        draft = nil
        searchFailure = nil
        searching = !text.isEmpty
        defer { if term == text { searching = false } }
        guard !text.isEmpty else { return }
        do {
            try await Task.sleep(for: .milliseconds(250))
            let results = try await lobby.client.silo.searchWatchTogetherMovies(text, forProfile: lobby.client.profile)
            guard !Task.isCancelled, isCurrent, term == text else { return }
            titles = results
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled, isCurrent, term == text { searchFailure = error.localizedDescription }
        }
    }

    private func submit() {
        guard submission == nil, let draft, isCurrent else { return }
        submission = Task {
            defer { submission = nil }
            do {
                try await lobby.suggestMovie(draft, in: context)
                if !Task.isCancelled && isCurrent { dismiss() }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled && isCurrent { failure = error.localizedDescription }
            }
        }
    }
}
