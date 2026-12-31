import SwiftUI

struct LibraryListsView: View {
    let client: LibraryListsClient
    let kind: LibraryListKind
    @State private var lists: [MediaItem]?
    @State private var error: String?

    var body: some View {
        List {
            if let lists {
                ForEach(lists) { list in
                    NavigationLink(value: list) {
                        Label(list.name, systemImage: kind.icon)
                    }
                }
                if lists.isEmpty {
                    ContentUnavailableView("No \(kind.title)", systemImage: kind.icon)
                }
            } else if error == nil {
                ProgressView()
            }
            if let error {
                Text(error).foregroundStyle(.secondary)
                Button("Try Again") { Task { await reload() } }
            }
        }
        .navigationTitle(kind.title)
        .task { await reload() }
        #if os(iOS)
        .refreshable { await reload() }
        #endif
    }

    private func reload() async {
        error = nil
        do { lists = try await client.lists(kind) }
        catch where Task.isCancelled {}
        catch { self.error = error.localizedDescription }
    }
}

#if os(iOS) || os(tvOS)
struct RenamePrivatePlaylistView: View {
    @Environment(\.dismiss) private var dismiss

    let client: LibraryListsClient
    let playlist: MediaItem
    let isCurrent: @MainActor () -> Bool
    let onVerified: (MediaItem) -> Void

    @State private var name: String
    @State private var pending: LibraryListsClient.PrivatePlaylistRename?
    @State private var saving = false
    @State private var error: String?

    init(client: LibraryListsClient, playlist: MediaItem, isCurrent: @escaping @MainActor () -> Bool,
         onVerified: @escaping (MediaItem) -> Void) {
        self.client = client
        self.playlist = playlist
        self.isCurrent = isCurrent
        self.onVerified = onVerified
        _name = State(initialValue: playlist.name)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Playlist Name", text: $name)
                    .disabled(saving || pending != nil)
                    .accessibilityIdentifier("playlist-rename.name")
                    .onSubmit(submit)
                Button(pending == nil ? "Save" : "Verify Rename", action: submit)
                    .disabled(saving || !canSubmit)
                    .accessibilityIdentifier("playlist-rename.save")
                if let error {
                    Text(error).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Rename Playlist")
            .interactiveDismissDisabled(saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(saving)
                }
            }
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSubmit: Bool { pending != nil || (!trimmedName.isEmpty && trimmedName != playlist.name) }

    private func submit() {
        guard !saving, canSubmit, isCurrent() else { return }
        let requestedName = trimmedName
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                let rename: LibraryListsClient.PrivatePlaylistRename
                if let pending {
                    rename = pending
                } else {
                    rename = try await client.prepareOwnedPrivatePlaylistRename(playlist, name: requestedName,
                                                                              whileCurrent: isCurrent)
                    // Keep a read-only receipt once submission begins, even if the response is interrupted.
                    pending = rename
                    try await client.submitOwnedPrivatePlaylistRename(rename, whileCurrent: isCurrent)
                }
                let playlist = try await client.verifyOwnedPrivatePlaylistRename(rename, whileCurrent: isCurrent)
                guard isCurrent() else { return }
                onVerified(playlist)
                dismiss()
            } catch is CancellationError {
            } catch where isCurrent() {
                self.error = error.localizedDescription
            } catch {}
        }
    }
}
#endif

struct AddToLibraryListView: View {
    @Environment(\.dismiss) private var dismiss

    let client: LibraryListsClient
    let kind: LibraryListKind
    let item: MediaItem
    var privatePlaylistIsCurrent: (@MainActor () -> Bool)? = nil
    var verifiesPrivatePlaylistMembership = false
    var allowsPrivatePlaylistCreation = false
    var addsSeriesToPrivatePlaylist = false
    var privatePlaylistEpisodeSeasonID: String? = nil
    var addsRecordedEpisodeToPrivatePlaylist = false
    @State private var pendingRecordingAddition: LibraryListsClient.RecordedEpisodePlaylistAddition?
    @State private var pendingSeriesAddition: LibraryListsClient.SeriesPlaylistAddition?
    #if os(tvOS)
    var playingAudioReceipt: Binding<LibraryListsClient.PlayingAudioPlaylistAddition?>? = nil
    #endif

    private var selectsPrivatePlaylist: Bool { privatePlaylistIsCurrent != nil }
    private var isCurrent: Bool { privatePlaylistIsCurrent?() ?? true }
    private var awaitsMembershipVerification: Bool {
        #if os(tvOS)
        if playingAudioReceipt?.wrappedValue != nil { return true }
        #endif
        return pendingSeriesAddition != nil || pendingRecordingAddition != nil
    }

    @State private var lists: [MediaItem]?
    @State private var newName = ""
    @State private var privateCreateAccepted = false
    @State private var pendingPrivateCreation: LibraryListsClient.PrivatePlaylistCreation?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if !selectsPrivatePlaylist || allowsPrivatePlaylistCreation { createSection }
                Section {
                    if let lists {
                        if lists.isEmpty {
                            let label: LocalizedStringKey = selectsPrivatePlaylist
                                ? LocalizedStringKey("No playlists found") : "No \(kind.title.lowercased()) yet"
                            Text(label).foregroundStyle(.secondary)
                        }
                        ForEach(lists) { list in
                            Button(list.name, systemImage: kind.icon) {
                                #if os(tvOS)
                                if let playingAudioReceipt {
                                    addPlayingAudio(to: list, receipt: playingAudioReceipt)
                                    return
                                }
                                #endif
                                if addsRecordedEpisodeToPrivatePlaylist {
                                    addRecording(to: list)
                                    return
                                }
                                if addsSeriesToPrivatePlaylist {
                                    addSeries(to: list)
                                    return
                                }
                                save {
                                    if let privatePlaylistIsCurrent {
                                        try await client.addToOwnedPrivatePlaylist(
                                            item, list: list, verifiesMembership: verifiesPrivatePlaylistMembership,
                                            episodeSeasonID: privatePlaylistEpisodeSeasonID,
                                            whileCurrent: privatePlaylistIsCurrent
                                        )
                                    } else {
                                        try await client.add(item, to: list, kind: kind)
                                    }
                                }
                            }
                            .disabled(saving || privateCreateAccepted || awaitsMembershipVerification)
                            .accessibilityIdentifier("library-list.item.\(list.id)")
                        }
                    } else if error == nil {
                        ProgressView()
                    }
                } header: {
                    if selectsPrivatePlaylist { Text("Playlists") }
                    else { Text("Existing \(kind.title)") }
                }
                if let pendingRecordingAddition, let privatePlaylistIsCurrent {
                    Button("Verify Playlist", systemImage: "arrow.clockwise") {
                        save {
                            try await client.verifyOwnedPrivateRecordedEpisodeAddition(pendingRecordingAddition,
                                                                                        whileCurrent: privatePlaylistIsCurrent)
                        }
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("library-list.verify-recording")
                }
                if let pendingSeriesAddition, let privatePlaylistIsCurrent {
                    Button("Verify Playlist", systemImage: "arrow.clockwise") {
                        save {
                            try await client.verifyOwnedPrivateSeriesPlaylistAddition(pendingSeriesAddition,
                                                                                       whileCurrent: privatePlaylistIsCurrent)
                        }
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("library-list.verify-series")
                }
                #if os(tvOS)
                if let playingAudioReceipt, let pending = playingAudioReceipt.wrappedValue, let privatePlaylistIsCurrent {
                    Button("Verify Playlist", systemImage: "arrow.clockwise") {
                        save {
                            try await client.verifyPlayingAudioPlaylistAddition(pending, whileCurrent: privatePlaylistIsCurrent)
                            playingAudioReceipt.wrappedValue = nil
                        }
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("library-list.verify-audio")
                }
                #endif
                if let error {
                    Section { Text(error).foregroundStyle(.secondary) }
                    if lists == nil {
                        let retryTitle: LocalizedStringKey = selectsPrivatePlaylist ? LocalizedStringKey("Try Again") : "Reload \(kind.title)"
                        Button(retryTitle) { Task { await fetchLists() } }
                    }
                }
            }
            .navigationTitle(selectsPrivatePlaylist ? LocalizedStringKey("Add to Playlist") : "Add to \(kind.singular)")
            .task { await fetchLists() }
            .interactiveDismissDisabled(saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(saving)
                }
            }
        }
    }

    private var createSection: some View {
        Section("New \(kind.singular)") {
            if selectsPrivatePlaylist {
                Text(item.name)
                    .accessibilityIdentifier("library-list.seed-title")
            }
            TextField("\(kind.singular) Name", text: $newName)
                .disabled(selectsPrivatePlaylist && (saving || privateCreateAccepted))
                .accessibilityIdentifier("library-list.name")
            Button(privateCreateAccepted ? "Verify Playlist" : "Create and Add",
                   systemImage: privateCreateAccepted ? "arrow.clockwise" : "plus", action: createPlaylist)
                .disabled(saving || awaitsMembershipVerification
                          || (privateCreateAccepted ? pendingPrivateCreation == nil : trimmedName.isEmpty))
                .accessibilityIdentifier("library-list.create")
        }
    }

    private func addRecording(to list: MediaItem) {
        guard !awaitsMembershipVerification, let privatePlaylistIsCurrent else { return }
        save {
            let addition = try await client.prepareOwnedPrivateRecordedEpisodeAddition(item, list: list,
                                                                                       whileCurrent: privatePlaylistIsCurrent)
            pendingRecordingAddition = addition
            do {
                try await client.submitOwnedPrivateRecordedEpisodeAddition(addition, whileCurrent: privatePlaylistIsCurrent)
            } catch MediaServerError.http(let status) where status == 403 || status == 404 {
                pendingRecordingAddition = nil
                throw MediaServerError.http(status)
            }
            try await client.verifyOwnedPrivateRecordedEpisodeAddition(addition, whileCurrent: privatePlaylistIsCurrent)
        }
    }

    private func addSeries(to list: MediaItem) {
        guard pendingSeriesAddition == nil, let privatePlaylistIsCurrent else { return }
        save {
            let addition = try await client.prepareOwnedPrivateSeriesPlaylistAddition(item, list: list,
                                                                                       whileCurrent: privatePlaylistIsCurrent)
            pendingSeriesAddition = addition
            do {
                try await client.submitOwnedPrivateSeriesPlaylistAddition(addition, whileCurrent: privatePlaylistIsCurrent)
            } catch MediaServerError.http(let status) where status == 403 || status == 404 {
                pendingSeriesAddition = nil
                throw MediaServerError.http(status)
            }
            try await client.verifyOwnedPrivateSeriesPlaylistAddition(addition, whileCurrent: privatePlaylistIsCurrent)
        }
    }

    #if os(tvOS)
    private func addPlayingAudio(to list: MediaItem, receipt: Binding<LibraryListsClient.PlayingAudioPlaylistAddition?>) {
        guard receipt.wrappedValue == nil, let privatePlaylistIsCurrent else { return }
        save {
            let addition = try await client.preparePlayingAudioPlaylistAddition(item, list: list,
                                                                                whileCurrent: privatePlaylistIsCurrent)
            do {
                try await client.submitPlayingAudioPlaylistAddition(addition, whileCurrent: privatePlaylistIsCurrent) {
                    receipt.wrappedValue = addition
                }
            } catch MediaServerError.http(let status) where status == 403 || status == 404 {
                receipt.wrappedValue = nil
                throw MediaServerError.http(status)
            }
            try await client.verifyPlayingAudioPlaylistAddition(addition, whileCurrent: privatePlaylistIsCurrent)
            receipt.wrappedValue = nil
        }
    }
    #endif

    private var trimmedName: String { newName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func createPlaylist() {
        let name = trimmedName
        save {
            if let privatePlaylistIsCurrent {
                let creation: LibraryListsClient.PrivatePlaylistCreation
                if let pendingPrivateCreation {
                    creation = pendingPrivateCreation
                } else {
                    guard !privateCreateAccepted else { throw MediaServerError.invalidResponse }
                    creation = try await client.createOwnedPrivatePlaylist(name: name, item: item,
                                                                           episodeSeasonID: privatePlaylistEpisodeSeasonID,
                                                                           allowsSeries: addsSeriesToPrivatePlaylist,
                                                                           requiresCompletedRecording: addsRecordedEpisodeToPrivatePlaylist,
                                                                           whileCurrent: privatePlaylistIsCurrent) {
                        privateCreateAccepted = true
                    }
                    pendingPrivateCreation = creation
                }
                try await client.verifyOwnedPrivatePlaylistCreation(creation, whileCurrent: privatePlaylistIsCurrent)
            } else {
                try await client.create(kind, name: name, item: item)
            }
        }
    }

    private func fetchLists() async {
        guard isCurrent else { return }
        error = nil
        do {
            if let privatePlaylistIsCurrent {
                #if os(tvOS)
                if playingAudioReceipt != nil {
                    let available = try await client.ownedPrivateMusicPlaylists(whileCurrent: privatePlaylistIsCurrent)
                    guard !Task.isCancelled, isCurrent else { return }
                    lists = available
                    return
                }
                #endif
                let available = try await client.ownedPrivatePlaylists(whileCurrent: privatePlaylistIsCurrent)
                guard !Task.isCancelled, isCurrent else { return }
                lists = available
            } else {
                lists = try await client.lists(kind)
            }
        } catch is CancellationError {
        } catch where !Task.isCancelled && isCurrent {
            self.error = error.localizedDescription
        } catch {}
    }

    private func save(_ work: @escaping () async throws -> Void) {
        guard !saving, isCurrent else { return }
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await work()
                if isCurrent { dismiss() }
            } catch is CancellationError {
            } catch where isCurrent {
                self.error = error.localizedDescription
            } catch {}
        }
    }
}

struct EditLibraryListView: View {
    @Environment(\.dismiss) private var dismiss

    let client: LibraryListsClient
    let list: MediaItem
    let kind: LibraryListKind
    var playlistRemovalScope: PlaylistEntryRemoval.Scope?
    var isPlaylistRemovalCurrent: (PlaylistEntryRemoval.Scope) -> Bool = { _ in false }
    var permitsPlaylistMoves = true
    var startsReordering = false

    @State private var entries: [MediaItem]?
    @State private var pendingRemoval: RemovalSelection?
    @State private var saving = false
    @State private var error: String?
    #if os(iOS)
    @State private var playlistEditMode = EditMode.inactive
    #endif
    #if os(iOS) || os(tvOS)
    @State private var verifiedMoveScope: PlaylistEntryRemoval.Scope?
    #endif

    private enum RowID: Hashable {
        case offset(Int)
        case occurrence(String)
    }

    private struct EditorRow: Identifiable {
        let id: RowID
        let index: Int
        let item: MediaItem
    }

    #if os(tvOS)
    private enum EditorFocus: Hashable {
        case row(RowID)
        case done
    }

    @FocusState private var editorFocus: EditorFocus?
    #endif

    private struct RemovalSelection {
        let item: MediaItem
        let occurrence: PlaylistEntryRemoval?
    }

    private var requiresExactPlaylistRemoval: Bool {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        #endif
        return kind == .playlist && client.server.session.kind == .jellyfin
    }

    private var removalConfirmationTitle: LocalizedStringKey {
        #if os(tvOS)
        if requiresExactPlaylistRemoval { return LocalizedStringKey("Remove from Playlist") }
        #endif
        return "Remove from \(kind.singular)?"
    }

    var body: some View {
        NavigationStack {
            List {
                if let entries {
                    let uniqueIDs = requiresExactPlaylistRemoval ? PlaylistEntryRemoval.uniqueEntryIDs(in: entries) : []
                    if entries.isEmpty {
                        ContentUnavailableView("No Titles", systemImage: kind.icon)
                    }
                    let rows = entries.enumerated().map { index, item in
                        EditorRow(id: rowID(for: item, at: index, uniqueIDs: uniqueIDs), index: index, item: item)
                    }
                    ForEach(rows) { row in
                        let index = row.index
                        let item = row.item
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name)
                                if !item.metadata.isEmpty {
                                    Text(item.metadata).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Menu("Manage \(item.name)", systemImage: "ellipsis.circle") {
                                if kind == .playlist {
                                    moveButton("Move Up", symbol: "arrow.up", entries: entries, uniqueIDs: uniqueIDs,
                                               from: index, to: index - 1)
                                    moveButton("Move Down", symbol: "arrow.down", entries: entries, uniqueIDs: uniqueIDs,
                                               from: index, to: index + 1)
                                }
                                let removalTitle: LocalizedStringKey = kind == .playlist
                                    ? LocalizedStringKey("Remove from Playlist") : "Remove from \(kind.singular)"
                                Button(removalTitle, systemImage: "minus.circle", role: .destructive) {
                                    chooseRemoval(item)
                                }
                                .disabled(!canRemove(item, uniqueIDs: uniqueIDs))
                            }
                            .labelStyle(.iconOnly)
                            .disabled(saving)
                            #if os(tvOS)
                            .focused($editorFocus, equals: .row(row.id))
                            .accessibilityIdentifier("library-list.edit.row.\(index).\(item.playlistEntryID ?? "")")
                            #elseif os(iOS)
                            .accessibilityIdentifier(requiresExactPlaylistRemoval ? "library-list.edit.row.\(index).\(item.playlistEntryID ?? "")" : "")
                            #endif
                        }
                        #if os(iOS)
                        .moveDisabled(saving)
                        #endif
                    }
                    #if os(iOS)
                    .onMove(perform: canDragOwnedEntries ? dragOwnedEntry : nil)
                    #endif
                } else if error == nil {
                    ProgressView()
                }
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Refresh") { Task { await reload() } }
                }
            }
            #if os(iOS)
            .environment(\.editMode, $playlistEditMode)
            #endif
            .navigationTitle(list.name)
            .task {
                await reload()
                #if os(iOS)
                if startsReordering && canDragOwnedEntries { playlistEditMode = .active }
                #endif
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .disabled(saving)
                        #if os(tvOS)
                        .focused($editorFocus, equals: .done)
                        #endif
                }
                #if os(iOS)
                if canDragOwnedEntries {
                    ToolbarItem(placement: .primaryAction) {
                        Button(playlistEditMode.isEditing ? "Done Reordering" : "Reorder") {
                            playlistEditMode = playlistEditMode.isEditing ? .inactive : .active
                        }
                        .disabled(saving)
                        .accessibilityIdentifier("library-list.edit.reorder")
                    }
                }
                #endif
            }
            .confirmationDialog(removalConfirmationTitle, isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ), titleVisibility: .visible, presenting: pendingRemoval) { selection in
                Button("Remove", role: .destructive) {
                    pendingRemoval = nil
                    remove(selection)
                }
                #if os(tvOS)
                if requiresExactPlaylistRemoval { Button("Cancel", role: .cancel) {} }
                #endif
            } message: { selection in
                Text("Remove \(selection.item.name) from \(list.name)?")
            }
            .interactiveDismissDisabled(saving)
        }
    }

    private func rowID(for item: MediaItem, at index: Int, uniqueIDs: Set<String>) -> RowID {
        #if os(iOS) || os(tvOS)
        if requiresExactPlaylistRemoval, let entryID = item.playlistEntryID, uniqueIDs.contains(entryID) {
            return .occurrence(entryID)
        }
        #endif
        return .offset(index)
    }

    @ViewBuilder
    private func moveButton(_ title: String, symbol: String, entries: [MediaItem], uniqueIDs: Set<String>,
                            from: Int, to: Int) -> some View {
        if let move = PlaylistEntryMove(entries: entries, from: from, to: to) {
            Button(title, systemImage: symbol) {
                #if os(iOS) || os(tvOS)
                if requiresExactPlaylistRemoval {
                    moveOwnedEntry(move, visible: entries, from: from)
                    return
                }
                #endif
                update {
                    try await client.move(move, in: list)
                    await reload()
                }
            }
            #if os(iOS) || os(tvOS)
            .disabled(requiresExactPlaylistRemoval && (!uniqueIDs.contains(move.entryID) || !canMoveOwnedEntries))
            #endif
        }
    }

    #if os(iOS)
    private var canDragOwnedEntries: Bool {
        guard canMoveOwnedEntries, let entries, entries.count > 1 else { return false }
        return PlaylistEntryRemoval.uniqueEntryIDs(in: entries).count == entries.count
    }

    private func dragOwnedEntry(_ offsets: IndexSet, to insertion: Int) {
        guard canDragOwnedEntries, let entries, let source = offsets.first,
              let move = PlaylistEntryMove(entries: entries, moving: offsets, insertingAt: insertion) else { return }
        moveOwnedEntry(move, visible: entries, from: source)
    }
    #endif

    #if os(iOS) || os(tvOS)
    private var canMoveOwnedEntries: Bool {
        guard permitsPlaylistMoves, let scope = verifiedMoveScope else { return false }
        return playlistRemovalScope == scope && isPlaylistRemovalCurrent(scope)
    }

    private func moveOwnedEntry(_ move: PlaylistEntryMove, visible: [MediaItem], from source: Int) {
        guard canMoveOwnedEntries, let scope = verifiedMoveScope else { return }
        func isCurrent() -> Bool {
            permitsPlaylistMoves && playlistRemovalScope == scope && isPlaylistRemovalCurrent(scope)
        }
        update {
            verifiedMoveScope = nil
            let updated: [MediaItem]
            do {
                updated = try await client.moveOwnedPlaylistEntry(from: source, to: move.index, in: list,
                                                                   visible: visible, whileCurrent: isCurrent)
            } catch {
                #if os(iOS)
                playlistEditMode = .inactive
                #endif
                throw error
            }
            guard isCurrent() else { return }
            entries = updated
            verifiedMoveScope = scope
            #if os(tvOS)
            Task {
                await Task.yield()
                guard isCurrent(), let entries, entries.indices.contains(move.index),
                      entries[move.index].playlistEntryID == move.entryID else { return }
                editorFocus = .row(.occurrence(move.entryID))
            }
            #endif
        }
    }
    #endif

    private func canRemove(_ item: MediaItem, uniqueIDs: Set<String>) -> Bool {
        guard kind == .playlist else { return true }
        guard let id = item.playlistEntryID, !id.isEmpty else { return false }
        guard requiresExactPlaylistRemoval else { return true }
        return uniqueIDs.contains(id) && playlistRemovalScope.map(isPlaylistRemovalCurrent) == true
    }

    private func chooseRemoval(_ item: MediaItem) {
        let occurrence = playlistRemovalScope.flatMap { PlaylistEntryRemoval(scope: $0, playlist: list, entry: item) }
        if requiresExactPlaylistRemoval {
            guard let occurrence, isPlaylistRemovalCurrent(occurrence.scope),
                  let entries, occurrence.isPresent(in: entries) else { return }
        }
        pendingRemoval = .init(item: item, occurrence: occurrence)
    }

    private func remove(_ selection: RemovalSelection) {
        update {
            if requiresExactPlaylistRemoval {
                guard let removal = selection.occurrence, playlistRemovalScope == removal.scope,
                      isPlaylistRemovalCurrent(removal.scope),
                      let entries, removal.isPresent(in: entries) else { return }
                #if os(tvOS)
                let priorIndex = entries.firstIndex(where: removal.matches)
                #endif
                try await client.removePlaylistEntry(removal, from: list, whileCurrent: {
                    playlistRemovalScope == removal.scope && isPlaylistRemovalCurrent(removal.scope)
                }) {
                    self.entries = $0
                }
                #if os(tvOS)
                if let priorIndex {
                    Task {
                        await Task.yield()
                        guard isPlaylistRemovalCurrent(removal.scope), let entries = self.entries else { return }
                        if entries.isEmpty {
                            editorFocus = .done
                        } else {
                            let index = min(priorIndex, entries.count - 1)
                            let uniqueIDs = PlaylistEntryRemoval.uniqueEntryIDs(in: entries)
                            editorFocus = .row(rowID(for: entries[index], at: index, uniqueIDs: uniqueIDs))
                        }
                    }
                }
                #endif
            } else {
                try await client.remove(entryID: selection.item.playlistEntryID, itemID: selection.item.id, from: list, kind: kind)
                await reload()
            }
        }
    }

    private func reload() async {
        error = nil
        #if os(iOS) || os(tvOS)
        verifiedMoveScope = nil
        #endif
        do {
            let updated = try await client.entries(in: list, kind: kind)
            #if os(iOS) || os(tvOS)
            if requiresExactPlaylistRemoval, permitsPlaylistMoves,
               let scope = playlistRemovalScope, isPlaylistRemovalCurrent(scope) {
                let complete = try? await client.isCompleteOwnedPlaylistOrder(in: list, visible: updated) {
                    playlistRemovalScope == scope && isPlaylistRemovalCurrent(scope)
                }
                guard !Task.isCancelled, playlistRemovalScope == scope, isPlaylistRemovalCurrent(scope) else { return }
                if complete == true { verifiedMoveScope = scope }
            }
            #endif
            entries = updated
        }
        catch where Task.isCancelled {}
        catch { self.error = error.localizedDescription }
    }

    private func update(_ work: @escaping () async throws -> Void) {
        guard !saving else { return }
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await work()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
