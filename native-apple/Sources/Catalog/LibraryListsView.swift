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

struct AddToLibraryListView: View {
    @Environment(\.dismiss) private var dismiss

    let client: LibraryListsClient
    let kind: LibraryListKind
    let item: MediaItem

    @State private var lists: [MediaItem]?
    @State private var newName = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("New \(kind.singular)") {
                    TextField("\(kind.singular) Name", text: $newName)
                        .accessibilityIdentifier("library-list.name")
                    Button("Create and Add", systemImage: "plus") {
                        save { try await client.create(kind, name: newName, item: item) }
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                }
                Section("Existing \(kind.title)") {
                    if let lists {
                        if lists.isEmpty {
                            Text("No \(kind.title.lowercased()) yet").foregroundStyle(.secondary)
                        }
                        ForEach(lists) { list in
                            Button(list.name, systemImage: kind.icon) {
                                save { try await client.add(item, to: list, kind: kind) }
                            }
                            .disabled(saving)
                        }
                    } else if error == nil {
                        ProgressView()
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.secondary) }
                    if lists == nil { Button("Reload \(kind.title)") { Task { await fetchLists() } } }
                }
            }
            .navigationTitle("Add to \(kind.singular)")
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

    private func fetchLists() async {
        error = nil
        do { lists = try await client.lists(kind) }
        catch where Task.isCancelled {}
        catch { self.error = error.localizedDescription }
    }

    private func save(_ work: @escaping () async throws -> Void) {
        guard !saving else { return }
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await work()
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct EditLibraryListView: View {
    @Environment(\.dismiss) private var dismiss

    let client: LibraryListsClient
    let list: MediaItem
    let kind: LibraryListKind

    @State private var entries: [MediaItem]?
    @State private var pendingRemoval: MediaItem?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let entries {
                    if entries.isEmpty {
                        ContentUnavailableView("No Titles", systemImage: kind.icon)
                    }
                    ForEach(Array(entries.enumerated()), id: \.offset) { index, item in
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
                                    moveButton("Move Up", symbol: "arrow.up", entries: entries, from: index, to: index - 1)
                                    moveButton("Move Down", symbol: "arrow.down", entries: entries, from: index, to: index + 1)
                                }
                                Button("Remove from \(kind.singular)", systemImage: "minus.circle", role: .destructive) {
                                    pendingRemoval = item
                                }
                                .disabled(kind == .playlist && item.playlistEntryID?.isEmpty != false)
                            }
                            .labelStyle(.iconOnly)
                            .disabled(saving)
                        }
                    }
                } else if error == nil {
                    ProgressView()
                }
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Refresh") { Task { await reload() } }
                }
            }
            .navigationTitle(list.name)
            .task { await reload() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.disabled(saving)
                }
            }
            .confirmationDialog("Remove from \(kind.singular)?", isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ), titleVisibility: .visible, presenting: pendingRemoval) { item in
                Button("Remove", role: .destructive) {
                    pendingRemoval = nil
                    update { try await client.remove(entryID: item.playlistEntryID, itemID: item.id, from: list, kind: kind) }
                }
            } message: { item in
                Text("Remove \(item.name) from \(list.name)?")
            }
            .interactiveDismissDisabled(saving)
        }
    }

    @ViewBuilder
    private func moveButton(_ title: String, symbol: String, entries: [MediaItem], from: Int, to: Int) -> some View {
        if let move = PlaylistEntryMove(entries: entries, from: from, to: to) {
            Button(title, systemImage: symbol) {
                update { try await client.move(move, in: list) }
            }
        }
    }

    private func reload() async {
        error = nil
        do { entries = try await client.entries(in: list, kind: kind) }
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
                await reload()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
