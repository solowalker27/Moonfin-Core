import SwiftUI

struct SyncPlayAlbumContext {
    let coordinator: SyncPlayCoordinator
    let server: ServerSession
    let isCurrent: @MainActor () -> Bool
}

struct SyncPlayAlbumActions {
    enum Operation {
        case create(String)
        case join(SyncPlayGroup)
    }

    let coordinator: SyncPlayCoordinator
    let isQueueLoaded: Bool
    let perform: @MainActor (Operation, NativePlayerSession) async throws -> Void
}

#if os(iOS)
struct SyncPlayAlbumCreationView: View {
    let coordinator: SyncPlayCoordinator
    let create: @MainActor (String) async throws -> Void
    let join: @MainActor (SyncPlayGroup) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var creating = false
    @State private var joining = false
    @State private var error: String?
    @FocusState private var editsName: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Group Name", text: $name)
                        .focused($editsName)
                        .disabled(creating)
                        .accessibilityIdentifier("syncPlay.album.name")
                } footer: {
                    Text("Share this album queue and your current playback position.")
                }
                if let error {
                    Text(error)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("syncPlay.album.error")
                }
                Section {
                    if creating {
                        ProgressView("Creating Group")
                            .accessibilityIdentifier("syncPlay.album.pending")
                    } else {
                        Button("Create and Start Together", action: submit)
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("syncPlay.album.create")
                    }
                }
                Section {
                    NavigationLink {
                        SyncPlayAlbumJoinView(coordinator: coordinator, joining: $joining, join: join) { dismiss() }
                    } label: {
                        Label("Join Group", systemImage: "person.2.wave.2")
                    }
                    .disabled(creating)
                    .accessibilityIdentifier("syncPlay.album.join.open")
                }
            }
            .navigationTitle("Watch Together")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(creating || joining)
                        .accessibilityIdentifier("syncPlay.album.cancel")
                }
            }
        }
        .interactiveDismissDisabled(creating || joining)
    }

    private func submit() {
        guard !creating else { return }
        let groupName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !groupName.isEmpty else { return }
        editsName = false
        creating = true
        error = nil
        Task {
            defer { creating = false }
            do {
                try await create(groupName)
                dismiss()
            } catch is CancellationError {
                error = String(localized: "The current playback changed.")
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct SyncPlayAlbumJoinView: View {
    let coordinator: SyncPlayCoordinator
    @Binding var joining: Bool
    let join: @MainActor (SyncPlayGroup) async throws -> Void
    let didJoin: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection: SyncPlayGroup?
    @State private var error: String?

    private var activeGroups: [SyncPlayGroup] {
        coordinator.groups.filter { $0.state == .playing || $0.state == .paused }
    }

    var body: some View {
        List {
            Section("Available Groups") {
                if joining {
                    ProgressView("Joining Group")
                        .accessibilityIdentifier("syncPlay.album.join.pending")
                } else if coordinator.loading {
                    ProgressView("Loading Groups")
                } else if activeGroups.isEmpty {
                    Text("No groups available").foregroundStyle(.secondary)
                }
                ForEach(activeGroups) { group in
                    Button {
                        selection = group
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.name)
                            Text(group.participants.formatted(.list(type: .and)))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(joining || coordinator.loading || !coordinator.confirmedAvailableGroups)
                    .accessibilityIdentifier("syncPlay.album.join.\(group.id)")
                }
            }
            if let error {
                Text(error)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("syncPlay.album.join.error")
            }
        }
        .navigationTitle("Join Group")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Back", systemImage: "chevron.backward") { dismiss() }
                    .disabled(joining)
                    .accessibilityIdentifier("syncPlay.album.join.back")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh Groups", systemImage: "arrow.clockwise") {
                    Task { await coordinator.refresh() }
                }
                .disabled(joining || coordinator.loading)
                .accessibilityIdentifier("syncPlay.album.join.refresh")
            }
        }
        .alert("Join SyncPlay group?", isPresented: Binding(
            get: { selection != nil }, set: { if !$0 { selection = nil } }
        ), presenting: selection) { group in
            Button("Cancel", role: .cancel) {}
            Button("Join") { submit(group) }
        } message: { _ in
            Text("Joining a SyncPlay group may replace your current playback queue. Continue?")
        }
        .task { await coordinator.refresh() }
    }

    private func submit(_ group: SyncPlayGroup) {
        guard !joining else { return }
        joining = true
        error = nil
        Task {
            defer { joining = false }
            do {
                try await join(group)
                didJoin()
            } catch is CancellationError {
                error = String(localized: "The current playback changed.")
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
#endif

#if os(tvOS)
struct TVSyncPlayAlbumActionsView: View {
    let coordinator: SyncPlayCoordinator
    let create: @MainActor (String) async throws -> Void
    let join: @MainActor (SyncPlayGroup) async throws -> Void

    private enum Focus: Hashable {
        case name, create, join, cancel, pending
    }

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Focus?
    @State private var groupName = ""
    @State private var creating = false
    @State private var showsJoin = false
    @State private var joining = false
    @State private var error: String?

    private var proposedName: String { groupName.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Watch Together").font(.largeTitle.bold())
            Text("Share this album queue and your current playback position.")
                .foregroundStyle(.secondary)
            TextField("Group Name", text: $groupName)
                .disabled(creating)
                .focused($focus, equals: .name)
                .accessibilityIdentifier("syncPlay.album.name")
            if let error {
                Text(error)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("syncPlay.album.error")
            }
            if creating {
                ProgressView("Creating Group")
                    .focusable()
                    .focusEffectDisabled()
                    .focused($focus, equals: .pending)
                    .accessibilityIdentifier("syncPlay.album.pending")
            } else {
                Button(action: submit) {
                    Text("Create and Start Together").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(proposedName.isEmpty)
                .focused($focus, equals: .create)
                .accessibilityIdentifier("syncPlay.album.create")
            }
            Button {
                showsJoin = true
            } label: {
                Label("Join Group", systemImage: "person.2.wave.2").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(creating)
            .focused($focus, equals: .join)
            .accessibilityIdentifier("syncPlay.album.join.open")
            Button(role: .cancel, action: close) {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(creating)
            .focused($focus, equals: .cancel)
            .accessibilityIdentifier("syncPlay.album.cancel")
        }
        .padding(64)
        .frame(idealWidth: 840)
        .defaultFocus($focus, .name)
        .onExitCommand(perform: close)
        .interactiveDismissDisabled(creating || joining)
        .sheet(isPresented: $showsJoin, onDismiss: restoreJoinFocus) {
            TVSyncPlayAlbumJoinView(coordinator: coordinator, joining: $joining, join: join) { dismiss() }
                .frame(idealWidth: 860, idealHeight: 700)
                .presentationSizing(.fitted)
        }
        .onChange(of: creating) { _, creating in
            focus = creating ? .pending : .cancel
        }
    }

    private func close() {
        guard !creating, !showsJoin, !joining else { return }
        dismiss()
    }

    private func restoreJoinFocus() {
        Task { @MainActor in
            await Task.yield()
            guard !showsJoin, !creating, !joining else { return }
            focus = .join
        }
    }

    private func submit() {
        let name = proposedName
        guard !creating, !name.isEmpty else { return }
        creating = true
        error = nil
        Task {
            defer { creating = false }
            do {
                try await create(name)
                dismiss()
            } catch is CancellationError {
                error = String(localized: "The current playback changed.")
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct TVSyncPlayAlbumJoinView: View {
    let coordinator: SyncPlayCoordinator
    @Binding var joining: Bool
    let join: @MainActor (SyncPlayGroup) async throws -> Void
    let didJoin: () -> Void

    private enum Focus: Hashable {
        case group(String), back, refresh, pending
    }

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Focus?
    @State private var selection: SyncPlayGroup?
    @State private var attemptedGroup: String?
    @State private var error: String?

    private var activeGroups: [SyncPlayGroup] {
        coordinator.groups.filter { $0.state == .playing || $0.state == .paused }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Available Groups") {
                    if joining {
                        ProgressView("Joining Group")
                            .focusable()
                            .focusEffectDisabled()
                            .focused($focus, equals: .pending)
                            .accessibilityIdentifier("syncPlay.album.join.pending")
                    } else if coordinator.loading {
                        ProgressView("Loading Groups")
                    } else if activeGroups.isEmpty {
                        Text("No groups available").foregroundStyle(.secondary)
                    }
                    ForEach(activeGroups) { group in
                        Button {
                            selection = group
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.name)
                                Text(group.participants.formatted(.list(type: .and)))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(joining || coordinator.loading || !coordinator.confirmedAvailableGroups)
                        .focused($focus, equals: .group(group.id))
                        .accessibilityIdentifier("syncPlay.album.join.\(group.id)")
                    }
                }
                if let error {
                    Text(error)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("syncPlay.album.join.error")
                }
            }
            .navigationTitle("Join Group")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back", action: close)
                        .disabled(joining)
                        .focused($focus, equals: .back)
                        .accessibilityIdentifier("syncPlay.album.join.back")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh Groups", systemImage: "arrow.clockwise") {
                        Task { await coordinator.refresh() }
                    }
                    .disabled(joining || coordinator.loading)
                    .focused($focus, equals: .refresh)
                    .accessibilityIdentifier("syncPlay.album.join.refresh")
                }
            }
            .alert("Join SyncPlay group?", isPresented: Binding(
                get: { selection != nil }, set: { if !$0 { selection = nil } }
            ), presenting: selection) { group in
                Button("Cancel", role: .cancel) {}
                Button("Join") { submit(group) }
            } message: { _ in
                Text("Joining a SyncPlay group may replace your current playback queue. Continue?")
            }
            .task {
                await coordinator.refresh()
                if !Task.isCancelled, coordinator.confirmedAvailableGroups, let first = activeGroups.first {
                    focus = .group(first.id)
                }
            }
            .onChange(of: joining) { _, joining in
                if joining {
                    focus = .pending
                } else if let attemptedGroup, activeGroups.contains(where: { $0.id == attemptedGroup }) {
                    focus = .group(attemptedGroup)
                } else {
                    focus = .back
                }
            }
        }
        .onExitCommand(perform: close)
        .interactiveDismissDisabled(joining)
    }

    private func close() {
        guard !joining else { return }
        dismiss()
    }

    private func submit(_ group: SyncPlayGroup) {
        guard !joining else { return }
        attemptedGroup = group.id
        joining = true
        error = nil
        Task {
            defer { joining = false }
            do {
                try await join(group)
                didJoin()
            } catch is CancellationError {
                error = String(localized: "The current playback changed.")
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
#endif

struct SyncPlayGroupsView: View {
    @Bindable var coordinator: SyncPlayCoordinator
    @State private var groupName = ""
    @State private var showsCreateGroup = false
    #if os(tvOS)
    private enum DirectoryFocus: Hashable {
        case reconnect, refresh
    }

    @FocusState private var directoryFocus: DirectoryFocus?
    @State private var appeared = false
    #endif

    private var usesConfirmedGroupDirectory: Bool {
        #if os(tvOS)
        true
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    private var canJoinDisplayedGroups: Bool {
        !usesConfirmedGroupDirectory || (coordinator.confirmedAvailableGroups && !coordinator.loading)
    }

    private var refreshGroupsButton: some View {
        Button("Refresh Groups", systemImage: "arrow.clockwise") {
            Task { await coordinator.refresh() }
        }
        .accessibilityIdentifier("syncPlay.refresh")
    }

    var body: some View {
        List {
            if let current = coordinator.group {
                Section("Your Group") {
                    LabeledContent("Group", value: current.name)
                    LabeledContent("Status", value: coordinator.isReconnecting ? "Reconnecting…" : current.state.title)
                    if !current.participants.isEmpty {
                        LabeledContent("Participants", value: current.participants.formatted(.list(type: .and)))
                    }
                    Button("Reconnect to Group", systemImage: "arrow.clockwise") {
                        Task { await coordinator.recoverConnection() }
                    }
                    .disabled(coordinator.isReconnecting)
                    .accessibilityIdentifier("syncPlay.reconnect")
                    #if os(tvOS)
                    .focused($directoryFocus, equals: .reconnect)
                    #endif
                    Button("Leave Group", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        Task { await coordinator.leave() }
                    }
                    .accessibilityIdentifier("syncPlay.leave")
                }
                Section {
                    NavigationLink {
                        SyncPlayQueueView(coordinator: coordinator)
                    } label: {
                        Label("Group Queue", systemImage: "list.bullet")
                    }
                    .accessibilityIdentifier("syncPlay.group.queue")
                }
                if current.state == .idle {
                    Section {
                        Text("Choose a movie, episode, or song from your library to start watching together.")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Section {
                    Button("Create Group", systemImage: "plus") {
                        groupName = ""
                        showsCreateGroup = true
                    }
                    .accessibilityIdentifier("syncPlay.create")
                    #if os(tvOS)
                    refreshGroupsButton.focused($directoryFocus, equals: .refresh)
                    #endif
                }
                Section("Available Groups") {
                    if coordinator.loading, coordinator.groups.isEmpty || usesConfirmedGroupDirectory {
                        ProgressView("Loading Groups")
                    } else if coordinator.groups.isEmpty {
                        Text("No groups available").foregroundStyle(.secondary)
                    }
                    ForEach(coordinator.groups) { group in
                        Button {
                            Task {
                                guard canJoinDisplayedGroups,
                                      !usesConfirmedGroupDirectory || coordinator.groups.contains(where: { $0.id == group.id })
                                else { return }
                                await coordinator.join(group)
                            }
                        } label: {
                            LabeledContent {
                                Text(group.participants.count.formatted())
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(group.name)
                                    Text(group.state.title).font(.subheadline).foregroundStyle(.secondary)
                                    if usesConfirmedGroupDirectory, !group.participants.isEmpty {
                                        Text(group.participants.formatted(.list(type: .and)))
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .disabled(!canJoinDisplayedGroups)
                        .accessibilityIdentifier("syncPlay.join.\(group.id)")
                    }
                }
            }
        }
        .navigationTitle("SyncPlay")
        .disabled(coordinator.changingMembership)
        .overlay {
            if coordinator.changingMembership {
                ProgressView().padding().background(.regularMaterial, in: .rect(cornerRadius: 14))
            }
        }
        #if os(tvOS)
        .onAppear {
            guard !appeared else { return }
            appeared = true
            if coordinator.group != nil { restoreMembershipFocus() }
        }
        .onChange(of: coordinator.changingMembership) { _, changing in
            if !changing { restoreMembershipFocus() }
        }
        #else
        .toolbar {
            ToolbarItem {
                refreshGroupsButton.disabled(coordinator.loading)
            }
        }
        #endif
        .task { await coordinator.refresh() }
        .alert("New SyncPlay Group", isPresented: $showsCreateGroup) {
            TextField("Group Name", text: $groupName)
                .accessibilityIdentifier("syncPlay.name")
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                Task { await coordinator.create(groupName) }
            }
            .disabled(groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    #if os(tvOS)
    private func restoreMembershipFocus() {
        Task { @MainActor in
            await Task.yield()
            guard !coordinator.changingMembership else { return }
            directoryFocus = coordinator.group == nil ? .refresh : .reconnect
        }
    }
    #endif
}

struct SyncPlayPlayback {
    let coordinator: SyncPlayCoordinator
    let selection: SyncPlaySelection
    let isMusic: Bool

    @MainActor
    var isDetached: Bool { coordinator.detachedPlaybackID == selection.id }

    @MainActor
    func stop() {
        if coordinator.isReconnecting {
            coordinator.closeConnection()
        } else {
            Task { await coordinator.perform(.stop) }
        }
    }
    func seek(_ position: TimeInterval) { Task { await coordinator.perform(.seek(position)) } }
}

struct SyncPlayControls: View {
    let playback: SyncPlayPlayback
    let player: NativePlayerSession
    @State private var scrubPosition: Double?
    @State private var showsQueue = false
    #if os(iOS) || os(tvOS)
    @State private var showsGroup = false
    #endif
    #if os(tvOS)
    var focusesMusicQueue = false
    @FocusState private var musicQueueFocused: Bool
    @FocusState private var groupButtonFocused: Bool
    #endif

    private var coordinator: SyncPlayCoordinator { playback.coordinator }
    private var playing: Bool { coordinator.group?.state == .playing }
    private var itemID: String { playback.selection.item.id }

    var body: some View {
        #if os(tvOS)
        if focusesMusicQueue {
            controls
                .focusSection()
                .defaultFocus($musicQueueFocused, true)
                .onPlayPauseCommand(perform: musicPlayPause)
        } else {
            controls
        }
        #else
        controls
        #endif
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if coordinator.isReconnecting {
                ProgressView("Reconnecting…").font(.subheadline)
            }
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                if let duration = player.navigationDuration {
                    #if os(tvOS)
                    if focusesMusicQueue {
                        ProgressView(value: min(duration, player.navigationPosition), total: duration)
                    } else {
                        progress(duration: duration)
                    }
                    #else
                    progress(duration: duration)
                    #endif
                }
            }
            .disabled(coordinator.pausedVideoHandoffBlocked)
            HStack {
                #if os(tvOS)
                if focusesMusicQueue, let duration = player.navigationDuration {
                    musicSeekButton(backward: true, duration: duration)
                }
                #endif
                Button("Previous Item", systemImage: "backward.end.fill") { send(.previous(itemID)) }
                    .disabled(coordinator.pausedVideoHandoffBlocked
                              || (coordinator.queue.map { $0.index <= 0 && $0.repeatMode == .none } ?? true))
                Button(playing ? "Pause Group" : "Play Group", systemImage: playing ? "pause.fill" : "play.fill") {
                    #if os(tvOS)
                    if focusesMusicQueue && coordinator.hasPendingTVMusicTransport { return }
                    #endif
                    send(playing ? .pause : .play)
                }
                .disabled(coordinator.pausedVideoHandoffBlocked)
                .accessibilityIdentifier("syncPlay.transport.toggle")
                Button("Next Item", systemImage: "forward.end.fill") { send(.next(itemID)) }
                    .disabled(coordinator.pausedVideoHandoffBlocked
                              || (coordinator.queue.map { $0.index + 1 >= $0.items.count && $0.repeatMode == .none } ?? true))
                queueButton
                #if os(tvOS)
                groupButton.focused($groupButtonFocused)
                if focusesMusicQueue, let duration = player.navigationDuration {
                    musicSeekButton(backward: false, duration: duration)
                }
                #elseif os(iOS)
                if UIDevice.current.userInterfaceIdiom == .phone { groupButton }
                #endif
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
        }
        .disabled(coordinator.isReconnecting)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 18)
        .padding(.bottom)
        .sheet(isPresented: $showsQueue, onDismiss: restoreMusicQueueFocus) {
            NavigationStack {
                #if os(tvOS)
                SyncPlayQueueView(coordinator: coordinator, close: { showsQueue = false },
                                  focusesCurrentOccurrence: focusesMusicQueue)
                #else
                SyncPlayQueueView(coordinator: coordinator, close: { showsQueue = false })
                #endif
            }
        }
        #if os(iOS) || os(tvOS)
        .sheet(isPresented: $showsGroup, onDismiss: restoreGroupButtonFocus) {
            SyncPlayPlayerGroupView(playback: playback, player: player)
        }
        #endif
    }

    #if os(tvOS)
    private func musicPlayPause() {
        guard !showsQueue, !showsGroup else { return }
        Task { await coordinator.toggleTVMusicTransport(player, selection: playback.selection) }
    }
    #endif

    private var queueButton: some View {
        Button("Group Queue", systemImage: "list.bullet") { showsQueue = true }
            .accessibilityIdentifier("syncPlay.transport.queue")
            #if os(tvOS)
            .focused($musicQueueFocused)
            #endif
    }

    private func restoreMusicQueueFocus() {
        #if os(tvOS)
        guard focusesMusicQueue, !playback.isDetached, coordinator.selection?.id == playback.selection.id else { return }
        musicQueueFocused = false
        Task { @MainActor in
            await Task.yield()
            guard !showsQueue, !playback.isDetached, coordinator.selection?.id == playback.selection.id else { return }
            musicQueueFocused = true
        }
        #endif
    }

    #if os(iOS) || os(tvOS)
    private var groupButton: some View {
        Button("SyncPlay Group", systemImage: "person.2.wave.2") { showsGroup = true }
            .accessibilityIdentifier("syncPlay.player.group")
    }

    private func restoreGroupButtonFocus() {
        #if os(tvOS)
        guard !playback.isDetached, coordinator.selection?.id == playback.selection.id else { return }
        groupButtonFocused = false
        Task { @MainActor in
            await Task.yield()
            guard !showsGroup, !playback.isDetached, coordinator.selection?.id == playback.selection.id else { return }
            groupButtonFocused = true
        }
        #endif
    }
    #endif

    #if os(tvOS)
    private func musicSeekButton(backward: Bool, duration: TimeInterval) -> some View {
        let title: LocalizedStringKey = backward ? "Back 15 Seconds" : "Forward 15 Seconds"
        return Button(title, systemImage: backward ? "gobackward.15" : "goforward.15") {
            let target = player.navigationPosition + (backward ? -15 : 15)
            playback.seek(min(duration, max(0, target)))
        }
        .labelStyle(.iconOnly)
    }
    #endif

    @ViewBuilder
    private func progress(duration: TimeInterval) -> some View {
        let position = min(duration, player.navigationPosition)
        #if os(tvOS)
        HStack {
            Button("Back 15 Seconds", systemImage: "gobackward.15") { playback.seek(max(0, position - 15)) }
                .labelStyle(.iconOnly)
            ProgressView(value: position, total: duration)
            Button("Forward 15 Seconds", systemImage: "goforward.15") { playback.seek(min(duration, position + 15)) }
                .labelStyle(.iconOnly)
        }
        #else
        Slider(value: Binding(get: { scrubPosition ?? position }, set: { scrubPosition = $0 }),
               in: 0...duration, onEditingChanged: { editing in
            if !editing, let scrubPosition {
                playback.seek(scrubPosition)
                self.scrubPosition = nil
            }
        }) {
            Text("Group Playback Position")
        }
        .accessibilityIdentifier("syncPlay.transport.position")
        #endif
    }

    private func send(_ action: SyncPlayRequest) { Task { await coordinator.perform(action) } }
}

#if os(iOS) || os(tvOS)
private struct SyncPlayPlayerGroupView: View {
    @Environment(\.dismiss) private var dismiss
    let playback: SyncPlayPlayback
    let player: NativePlayerSession
    @State private var leaveError: String?
    @State private var ignoreWaitError: String?

    private var coordinator: SyncPlayCoordinator { playback.coordinator }

    var body: some View {
        NavigationStack {
            List {
                if let group = coordinator.group {
                    Section {
                        LabeledContent("Group", value: group.name)
                        if !group.participants.isEmpty {
                            LabeledContent("Participants", value: group.participants.formatted(.list(type: .and)))
                        }
                    }
                    Section {
                        Toggle("Don’t Wait for This Device", isOn: Binding(
                            get: { coordinator.ignoreWait },
                            set: { value in Task { await updateIgnoreWait(value) } }
                        ))
                        .disabled(coordinator.changingIgnoreWait)
                        .accessibilityIdentifier("syncPlay.player.ignoreWait")
                        if let ignoreWaitError {
                            Text(ignoreWaitError)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("syncPlay.player.ignoreWaitError")
                        }
                    }
                    Section {
                        Button("Leave Group", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            Task { await leave() }
                        }
                        .accessibilityIdentifier("syncPlay.player.leave")
                        if let leaveError {
                            Text(leaveError)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("syncPlay.player.leaveError")
                        }
                    }
                }
            }
            .navigationTitle("SyncPlay Group")
            .disabled(coordinator.changingMembership || coordinator.isReconnecting)
            .interactiveDismissDisabled(coordinator.changingMembership)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(tvOS)
        .onExitCommand {
            if !coordinator.changingMembership { dismiss() }
        }
        #endif
    }

    private func updateIgnoreWait(_ enabled: Bool) async {
        ignoreWaitError = nil
        do {
            try await coordinator.setIgnoreWait(enabled)
        } catch is CancellationError {
        } catch {
            ignoreWaitError = error.localizedDescription
        }
    }

    private func leave() async {
        leaveError = nil
        do {
            try await coordinator.leaveCurrentPlayback(playback.selection, player: player)
        } catch is CancellationError {
        } catch {
            leaveError = error.localizedDescription
        }
    }
}
#endif

extension SyncPlayGroup.Status {
    var title: String {
        switch self {
        case .idle: "Ready"
        case .waiting: "Waiting"
        case .paused: "Paused"
        case .playing: "Playing"
        }
    }
}
