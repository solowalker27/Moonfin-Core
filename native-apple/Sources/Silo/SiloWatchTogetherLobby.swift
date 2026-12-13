import SwiftUI

@MainActor @Observable
final class SiloWatchTogetherLobby {
    enum Connection: String {
        case connecting = "Connecting"
        case connected = "Connected"
        case disconnected = "Disconnected"
    }

    struct Notice {
        let title: String
        let message: String
    }

    let client: SiloWatchTogetherClient
    private(set) var room: SiloWatchTogetherRoom?
    private(set) var connection = Connection.disconnected
    private(set) var busy = false
    var notice: Notice?

    @ObservationIgnored private var access: SiloWatchTogetherClient.Access?
    @ObservationIgnored private var pendingCreation: UUID?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var socket: SiloWatchTogetherSocket?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var socketID: UUID?

    init(client: SiloWatchTogetherClient) { self.client = client }

    deinit {
        socket?.close()
        reading?.cancel()
        operation?.cancel()
    }

    func create() {
        guard !busy, room == nil else { return }
        let id = pendingCreation ?? UUID()
        pendingCreation = id
        run { [weak self, client] in
            let current = try await client.create(id: id)
            try Task.checkCancellation()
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
        guard !busy, connection == .disconnected, let access else { return }
        run { [weak self, client] in
            let current = try await client.renew(access)
            try Task.checkCancellation()
            try await self?.connect(current)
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

    private func connect(_ access: SiloWatchTogetherClient.Access) async throws {
        stopSocket()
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
                    self?.socketFailed(id)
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
            self.room = snapshot
            let connectedSelf = (snapshot.members ?? []).contains {
                $0.isSelf && $0.connected && $0.id.utf8.elementsEqual(client.profile.id.utf8)
            }
            connection = connectedSelf ? .connected : .connecting
        case "room_closed":
            return departed("Silo ended this room.")
        case "removed":
            return departed("Silo removed this profile from the room.")
        case "connection_replaced":
            return departed("This profile joined the room on another device.")
        case "error" where event.code == "not_found" || event.code == "gone":
            return departed("Silo could no longer find this room.")
        default:
            break
        }
        return true
    }

    private func departed(_ message: String) -> Bool {
        clearRoom()
        notice = Notice(title: "Room Disconnected", message: message)
        return false
    }

    private func socketFailed(_ id: UUID) {
        guard socketID == id else { return }
        stopSocket()
    }

    private func clearRoom() {
        stopSocket()
        access = nil
        room = nil
    }

    private func stopSocket() {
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
    @FocusState private var editingInvitation: Bool

    var body: some View {
        NavigationStack {
            Form {
                if let room = lobby.room {
                    currentRoom(room)
                } else {
                    Section {
                        Button("Create Room", systemImage: "plus") { lobby.create() }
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
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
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
                        if !member.connected { Text("Disconnected") }
                    } label: {
                        Text(member.name)
                    }
                }
            }
        }

        Section {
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
