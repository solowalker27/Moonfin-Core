import Foundation
import Observation

@MainActor @Observable
final class MoonbaseWatchPartyCoordinator {
    let client: MoonbaseWatchPartyClient

    private(set) var available = false
    private(set) var rooms: [MoonbaseWatchPartySummary] = []
    private(set) var refreshing = false
    private(set) var changingMembership = false
    private(set) var reconnecting = false
    private(set) var monitorID: UUID?
    private(set) var roomState: MoonbaseWatchPartyRoomState?
    private(set) var error: String?
    var room: MoonbaseWatchPartyRoom? { roomState?.room }
    private(set) var stagedTitle: String?
    private(set) var changingPlayback = false
    private(set) var requestedPlayback: UUID?
    var playbackSelection: MoonbaseWatchPartySelection? { client.supportsPlayback ? room?.selection : nil }
    var playbackCommand: MoonbaseWatchPartyCommand? { roomState?.command }
    var clockOffset: Double { clock.offset }

    @ObservationIgnored private var access: MoonbaseWatchPartyAccess?
    @ObservationIgnored private var membershipAttempt = UUID()
    @ObservationIgnored private var leaving = false
    @ObservationIgnored private var clock = MoonbaseWatchPartyClock()

    init(client: MoonbaseWatchPartyClient) { self.client = client }

    func checkAvailability() async {
        do {
            let config = try await client.configuration()
            if !Task.isCancelled { available = config?.enabled == true }
        } catch {
            if !Task.isCancelled, room == nil { available = false }
        }
    }

    func refresh() async {
        guard available, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let result = try await client.rooms()
            try Task.checkCancellation()
            rooms = result
            if room == nil { error = nil }
        } catch where Task.isCancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }

    func join(_ intent: MoonbaseWatchPartyClient.Join, pin: String? = nil) async throws {
        try await enter { try await client.join(intent, pin: pin) }
    }

    func create(pin: String? = nil) async throws {
        try await enter { try await client.create(pin: pin) }
    }

    func stage(_ selected: MediaItem) async {
        guard MoonbaseWatchPartyClient.isSharedVideo(selected) else { return }
        await changePlayback { access in
            let room = try await client.stage(access, contentID: selected.id)
            stagedTitle = selected.name
            return room
        }
    }

    func startPlayback() async {
        guard room?.selectedContentID != nil else { return }
        await changePlayback { try await client.start($0) }
    }

    func stopPlayback() async {
        await changePlayback { try await client.stop($0) }
    }

    func reopenPlayback() { requestedPlayback = UUID() }

    func notePlaybackFailure(_ error: Error) { self.error = error.localizedDescription }

    private func changePlayback(_ action: (MoonbaseWatchPartyAccess) async throws -> MoonbaseWatchPartyRoom) async {
        guard client.supportsPlayback, room?.isHost == true, !changingPlayback, let access, let id = monitorID else { return }
        changingPlayback = true
        defer { if monitorID == id { changingPlayback = false } }
        do {
            let updated = try await action(access)
            guard monitorID == id, !Task.isCancelled else { return }
            roomState?.apply([.init(type: "snapshot", room: updated, command: nil, clientSentAt: nil,
                                    serverReceivedAt: nil, serverSentAt: nil)])
        } catch {
            if monitorID == id, !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func sendPlayback(_ messages: [MoonbaseWatchPartyMessage], selection: MoonbaseWatchPartySelection) async throws {
        guard let access, playbackSelection?.id == selection.id else { return }
        let received = try await client.post(messages, access: access)
        guard playbackSelection?.id == selection.id, !Task.isCancelled else { return }
        roomState?.apply(received)
        if let termination = roomState?.termination {
            endFromServer(termination)
            return
        }
        for event in received where event.type == "pong" {
            guard let sent = MoonbaseWatchPartyCommand.date(event.clientSentAt),
                  let received = MoonbaseWatchPartyCommand.date(event.serverReceivedAt),
                  let replied = MoonbaseWatchPartyCommand.date(event.serverSentAt) else { continue }
            clock.observe(clientSent: sent, serverReceived: received, serverSent: replied, clientReceived: .now)
        }
    }

    private func enter(_ operation: () async throws -> MoonbaseWatchPartyAccess) async throws {
        guard available, !changingMembership, access == nil else { return }
        changingMembership = true
        let attempt = membershipAttempt
        defer { if membershipAttempt == attempt { changingMembership = false } }
        let result = try await operation()
        guard membershipAttempt == attempt, !Task.isCancelled else {
            try? await client.leave(result)
            return
        }
        error = nil
        access = result
        roomState = MoonbaseWatchPartyRoomState(access: result)
        monitorID = UUID()
    }

    func leave(close: Bool = false) async {
        guard !changingMembership, let access else { return }
        if close && room?.isHost != true { return }
        let id = monitorID
        changingMembership = true
        leaving = true
        defer {
            if monitorID == id {
                changingMembership = false
                leaving = false
            }
        }
        do {
            if close {
                try await client.close(access)
            } else {
                try await client.leave(access)
            }
            guard monitorID == id else { return }
            clear()
            await refresh()
        } catch let failure as MoonbaseWatchPartyError where failure.status == 404 || failure.code == "disabled" {
            if monitorID == id { clear() }
        } catch {
            if monitorID == id {
                self.error = error.localizedDescription
                changingMembership = false
                leaving = false
                monitorID = UUID()
            }
        }
    }

    func disconnect() {
        let prior = access
        clear()
        if let prior { Task { try? await client.leave(prior) } }
    }

    func monitor(_ id: UUID?) async {
        guard let id, monitorID == id, let access else { return }
        var wait = 0
        var retry = 1
        while !Task.isCancelled, monitorID == id, let current = roomState {
            do {
                let start = ContinuousClock.now
                let page = try await client.events(access, cursor: current.cursor, wait: wait)
                guard !Task.isCancelled, monitorID == id else { return }
                roomState?.apply(page)
                if let termination = roomState?.termination {
                    if !leaving { endFromServer(termination) }
                    return
                }
                reconnecting = false
                if wait > 0, start.duration(to: .now) < .milliseconds(250) {
                    try await Task.sleep(for: .milliseconds(250))
                }
                wait = 25
                retry = 1
            } catch where Task.isCancelled {
                return
            } catch let failure as MoonbaseWatchPartyError
                where failure.code == "disabled" || [401, 403, 404].contains(failure.status ?? 0) {
                guard monitorID == id else { return }
                if !leaving {
                    endFromServer(failure.status == 403 || failure.status == 401 ? .removed : .closed)
                }
                return
            } catch {
                guard monitorID == id, !Task.isCancelled else { return }
                reconnecting = true
                do { try await Task.sleep(for: .seconds(retry)) } catch { return }
                retry = min(2 * retry, 15)
                wait = 0
            }
        }
    }

    private func endFromServer(_ termination: MoonbaseWatchPartyRoomState.Termination) {
        clear()
        error = switch termination {
        case .closed: "The watch party ended."
        case .removed: "Your profile is no longer in this watch party."
        }
        Task { await refreshKeepingError() }
    }

    private func refreshKeepingError() async {
        let notice = error
        await refresh()
        if error == nil, room == nil { error = notice }
    }

    private func clear() {
        membershipAttempt = UUID()
        access = nil
        roomState = nil
        monitorID = nil
        reconnecting = false
        changingMembership = false
        changingPlayback = false
        requestedPlayback = nil
        stagedTitle = nil
        clock = MoonbaseWatchPartyClock()
        leaving = false
        error = nil
    }
}
