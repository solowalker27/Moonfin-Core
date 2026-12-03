import SwiftUI

struct MoonbaseWatchPartiesView: View {
    let coordinator: MoonbaseWatchPartyCoordinator

    @State private var code = ""
    @State private var pin = ""
    @State private var codeError: String?
    @State private var prompt: PINPrompt?
    @State private var confirmingEnd = false
    @State private var titleQuery = ""
    @State private var matchingTitles: [MediaItem] = []

    private struct PINPrompt: Identifiable {
        var id = UUID()
        let action: Action
        var error: String?
    }

    private enum Action {
        case create
        case join(MoonbaseWatchPartyClient.Join)

        var isCreate: Bool {
            if case .create = self { return true }
            return false
        }
    }

    var body: some View {
        List {
            if let room = coordinator.room {
                currentRoom(room)
            } else {
                joinSections
            }
            if let error = coordinator.error {
                Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Watch Parties")
        .task { await coordinator.refresh() }
        .task(id: titleQuery) { await findTitles(titleQuery) }
        .onChange(of: coordinator.room?.isVoting) {
            titleQuery = ""
            matchingTitles = []
        }
        #if os(iOS)
        .refreshable { await coordinator.refresh() }
        #endif
        .toolbar {
            if coordinator.room == nil {
                ToolbarItem {
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task { await coordinator.refresh() }
                    }
                    .disabled(coordinator.refreshing)
                }
            }
        }
        .sheet(item: $prompt, onDismiss: { pin = "" }) { request in
            NavigationStack {
                Form {
                    Section {
                        SecureField(request.action.isCreate ? "Room PIN (Optional)" : "Room PIN", text: $pin)
                            .accessibilityIdentifier("watchParty.pin")
                        if let error = prompt?.error { Text(error).foregroundStyle(.secondary) }
                    }
                }
                .navigationTitle(request.action.isCreate ? "Start Watch Party" : "Join Watch Party")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { prompt = nil }
                            .disabled(coordinator.changingMembership)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(request.action.isCreate ? "Start" : "Join") {
                            perform(request.action, pin: pin, inPrompt: true)
                        }
                        .disabled(coordinator.changingMembership)
                        .accessibilityIdentifier("watchParty.confirm")
                    }
                }
            }
            .interactiveDismissDisabled(coordinator.changingMembership)
        }
        .alert("End Watch Party?", isPresented: $confirmingEnd) {
            Button("Cancel", role: .cancel) {}
            Button("End Watch Party", role: .destructive) { Task { await coordinator.leave(close: true) } }
        } message: {
            Text("This ends the party for everyone in the room.")
        }
    }

    @ViewBuilder private var joinSections: some View {
        Section("Join with a Code") {
            TextField("Room Code or Invitation", text: $code)
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                #endif
                .accessibilityIdentifier("watchParty.code")
            Button("Join", systemImage: "person.badge.plus") { perform(.join(.code(code))) }
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || coordinator.changingMembership)
                .accessibilityIdentifier("watchParty.join")
            if let codeError { Text(codeError).foregroundStyle(.secondary) }
        }
        Section("Open Rooms") {
            if coordinator.refreshing && coordinator.rooms.isEmpty {
                ProgressView("Finding Watch Parties")
            } else if coordinator.rooms.isEmpty {
                Text("No watch parties are open.").foregroundStyle(.secondary)
            }
            ForEach(coordinator.rooms) { room in
                Button {
                    let action = Action.join(.room(room.id))
                    if room.hasPIN == true && room.isMember != true {
                        prompt = PINPrompt(action: action)
                    } else {
                        perform(action)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(room.title ?? room.hostName ?? "Watch Party", systemImage: room.hasPIN == true ? "lock" : "person.2")
                        if let host = room.hostName, room.title != nil {
                            Text("Hosted by \(host)").font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let count = room.memberCount {
                            Text("\(count) members").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(coordinator.changingMembership)
                .accessibilityIdentifier("watchParty.room.\(room.id)")
            }
        }
        Section {
            Button("Start Watch Party", systemImage: "plus") { prompt = PINPrompt(action: .create) }
                .disabled(coordinator.changingMembership)
                .accessibilityIdentifier("watchParty.start")
        }
    }

    @ViewBuilder private func currentRoom(_ room: MoonbaseWatchPartyRoom) -> some View {
        Section("Your Watch Party") {
            if let code = room.code, !code.isEmpty {
                LabeledContent("Room Code", value: MoonbaseWatchPartyClient.displayCode(code))
                    .accessibilityIdentifier("watchParty.activeCode")
                #if os(iOS)
                if let url = coordinator.client.inviteURL(for: room) {
                    ShareLink(item: url) { Label("Share Invitation", systemImage: "square.and.arrow.up") }
                }
                #endif
            }
            MoonbaseWatchPartyConversationButton(coordinator: coordinator)
            if coordinator.reconnecting { ProgressView("Reconnecting") }
            if room.phase == "playing" {
                if coordinator.playbackSelection != nil {
                    Button("Join Playback", systemImage: "play.circle") { coordinator.reopenPlayback() }
                    if room.isHost {
                        Button("Return to Lobby", systemImage: "stop.circle") { Task { await coordinator.stopPlayback() } }
                    }
                } else {
                    Label("Playback in Progress", systemImage: "play.circle")
                }
            }
        }
        if room.phase != "playing", room.isHost {
            Section {
                Toggle("Vote on Movies", isOn: Binding(
                    get: { coordinator.room?.isVoting == true },
                    set: { enabled in Task { await coordinator.setVoting(enabled) } }
                ))
                .disabled(coordinator.changingSuggestions || coordinator.changingPlayback)
                .accessibilityIdentifier("watchParty.voting")
            }
        }
        if room.phase != "playing", room.isVoting {
            suggestionList(host: room.isHost)
        }
        if room.isHost, room.phase != "playing", room.isVoting || coordinator.client.supportsPlayback {
            Section(room.isVoting ? "Suggest a Movie" : "Choose a Title") {
                TextField("Search Your Library", text: $titleQuery)
                    .accessibilityIdentifier("watchParty.titleSearch")
                ForEach(matchingTitles.prefix(12)) { item in
                    Button(item.name, systemImage: item.artworkSymbol) {
                        Task {
                            if room.isVoting { await coordinator.suggest(item) }
                            else { await coordinator.stage(item) }
                            titleQuery = ""
                        }
                    }
                    .disabled(coordinator.changingPlayback || coordinator.changingSuggestions)
                }
                if !room.isVoting, room.selectedContentID != nil {
                    if let title = coordinator.stagedTitle { Text(title).font(.headline) }
                    Button("Start Playback", systemImage: "play.fill") { Task { await coordinator.startPlayback() } }
                        .disabled(coordinator.changingPlayback)
                        .accessibilityIdentifier("watchParty.startPlayback")
                }
            }
        }
        Section("Members") {
            ForEach(room.members) { member in
                HStack {
                    Text(member.name)
                    Spacer()
                    if member.isSelf == true {
                        Text("You").foregroundStyle(.secondary)
                    }
                    if member.isHost == true {
                        Text("Host").foregroundStyle(.secondary)
                    }
                    if member.connected == false {
                        Text("Disconnected").foregroundStyle(.secondary)
                    }
                }
            }
        }
        Section {
            Button("Leave Watch Party", role: .destructive) {
                Task { await coordinator.leave() }
            }
            .disabled(coordinator.changingMembership)
            .accessibilityIdentifier("watchParty.leave")
            if room.isHost {
                Button("End Watch Party", role: .destructive) { confirmingEnd = true }
                    .disabled(coordinator.changingMembership)
            }
        }
    }

    private func suggestionList(host: Bool) -> some View {
        Section("Movie Suggestions") {
            if coordinator.suggestions.isEmpty {
                Text("No movies have been suggested.").foregroundStyle(.secondary)
            }
            ForEach(coordinator.suggestions) { suggestion in
                VStack(alignment: .leading, spacing: 8) {
                    Text(suggestion.title.isEmpty ? "Suggested Movie" : suggestion.title)
                        .font(.headline)
                    if let subtitle = suggestion.subtitle, !subtitle.isEmpty {
                        Text(subtitle).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button(suggestion.votedByMe ? "Remove Vote" : "Vote", systemImage: suggestion.votedByMe ? "hand.thumbsup.fill" : "hand.thumbsup") {
                            Task { await coordinator.vote(suggestion) }
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("watchParty.suggestion.vote.\(suggestion.id)")
                        Text("\(suggestion.voteCount) votes")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("watchParty.suggestion.tally.\(suggestion.id)")
                        if host {
                            Spacer()
                            Menu("Suggestion Options", systemImage: "ellipsis.circle") {
                                if coordinator.client.supportsPlayback {
                                    Button("Choose for Playback") {
                                        Task { await coordinator.pickSuggestion(suggestion) }
                                    }
                                }
                                Button("Remove Suggestion", role: .destructive) {
                                    Task { await coordinator.removeSuggestion(suggestion) }
                                }
                            }
                            .buttonStyle(.borderless)
                            .labelStyle(.iconOnly)
                        }
                    }
                    .disabled(coordinator.changingSuggestions)
                }
            }
        }
    }

    private func perform(_ action: Action, pin: String? = nil, inPrompt: Bool = false) {
        codeError = nil
        Task {
            do {
                switch action {
                case .create: try await coordinator.create(pin: pin)
                case .join(let intent): try await coordinator.join(intent, pin: pin)
                }
                if coordinator.room != nil {
                    prompt = nil
                    code = ""
                }
            } catch let failure as MoonbaseWatchPartyError where failure.needsPIN && !inPrompt {
                prompt = PINPrompt(action: action)
            } catch {
                if inPrompt {
                    prompt?.error = error.localizedDescription
                } else {
                    codeError = error.localizedDescription
                }
            }
        }
    }

    private func findTitles(_ input: String) async {
        matchingTitles = []
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, let room = coordinator.room, room.isHost,
              room.isVoting || coordinator.client.supportsPlayback else { return }
        do {
            try await Task.sleep(for: .milliseconds(250))
            let titles = try await coordinator.client.searchPlayableTitles(term)
            if !Task.isCancelled, input == titleQuery, room.isVoting == coordinator.room?.isVoting {
                matchingTitles = room.isVoting ? titles.filter { $0.type == "Movie" } : titles
            }
        } catch {}
    }
}
