import SwiftUI

struct LibraryNavigationSettingsView: View {
    typealias Snapshot = LibraryNavigationSettingsClient.Snapshot
    typealias Configuration = MediaServer.LatestConfiguration

    let isActive: @MainActor () -> Bool
    let loadSettings: @MainActor () async throws -> Snapshot
    let saveVisibility: @MainActor (Bool, MediaItem) async throws -> Configuration
    let saveOrder: @MainActor ([MediaItem]) async throws -> Configuration
    let onSaved: @MainActor (Snapshot) async -> Void
    var onSessionError: @MainActor (any Error) -> Bool = { _ in false }

    @State private var settings: Snapshot?
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var saving = false
    @State private var attempts = 0

    var body: some View {
        Group {
            if !isActive() {
                ContentUnavailableView("Profile Unavailable", systemImage: "person.crop.circle.badge.xmark")
            } else if let settings {
                if settings.libraries.isEmpty {
                    ContentUnavailableView("No Libraries", systemImage: "rectangle.stack")
                } else {
                    List {
                        Section("Show in Navigation") {
                            ForEach(Array(settings.libraries.enumerated()), id: \.element.id) { index, library in
                                libraryRow(library, index: index, count: settings.libraries.count)
                            }
                            #if os(iOS)
                            .onMove(perform: move)
                            #endif
                        }
                    }
                    #if os(iOS)
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) {
                            EditButton().disabled(saving || settings.libraries.count < 2)
                        }
                    }
                    #endif
                }
            } else if let loadError {
                ContentUnavailableView {
                    Label("Couldn’t Load Libraries", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Retry") { attempts += 1 }
                }
            } else {
                ProgressView("Loading Libraries")
            }
        }
        .navigationTitle("Library Navigation")
        .task(id: attempts) { await load() }
        .alert("Couldn’t Save Library Navigation", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private func libraryRow(_ library: MediaItem, index: Int, count: Int) -> some View {
        HStack {
            Toggle(library.name, isOn: Binding(
                get: { LibraryNavigationSettingsClient.isVisible(library, excluded: Set(settings?.configuration.hiddenViews ?? [])) },
                set: { visible in save { try await saveVisibility(visible, library) } }
            ))
            .accessibilityIdentifier("library.navigation.\(library.id)")
            if count > 1 {
                Menu {
                    Button("Move Up", systemImage: "arrow.up") { moveOne(index, to: index - 1) }
                        .disabled(index == 0)
                    Button("Move Down", systemImage: "arrow.down") { moveOne(index, to: index + 1) }
                        .disabled(index + 1 == count)
                } label: {
                    Label("Reorder \(library.name)", systemImage: "arrow.up.arrow.down")
                        .labelStyle(.iconOnly)
                }
                #if os(iOS)
                .buttonStyle(.borderless)
                #endif
                .accessibilityIdentifier("library.navigation.order.\(library.id)")
            }
        }
        .disabled(saving)
    }

    private func load() async {
        guard isActive() else { return }
        loadError = nil
        do {
            let result = try await loadSettings()
            if isActive() && !Task.isCancelled { settings = result }
        } catch {
            if isActive() && !Task.isCancelled && !onSessionError(error) { loadError = error.localizedDescription }
        }
    }

    private func moveOne(_ index: Int, to destination: Int) {
        guard let settings, settings.libraries.indices.contains(index),
              settings.libraries.indices.contains(destination), index != destination else { return }
        move(from: IndexSet(integer: index), to: destination > index ? destination + 1 : destination)
    }

    private func move(from indices: IndexSet, to destination: Int) {
        guard let state = settings else { return }
        var reordered = state.libraries
        reordered.move(fromOffsets: indices, toOffset: destination)
        guard reordered.map(\.id) != state.libraries.map(\.id) else { return }
        save(reordered: reordered) { try await saveOrder(reordered) }
    }

    private func save(reordered: [MediaItem]? = nil, write: @escaping @MainActor () async throws -> Configuration) {
        guard !saving, isActive(), let original = settings else { return }
        saving = true
        if let reordered { settings = .init(libraries: reordered, configuration: original.configuration) }
        Task {
            defer { saving = false }
            do {
                let configuration = try await write()
                guard isActive() else { return }
                let ordered = LibraryNavigationSettingsClient.arranged(original.libraries, configuration: configuration,
                                                                       includeHidden: true)
                let updated = Snapshot(libraries: ordered, configuration: configuration)
                settings = updated
                await onSaved(updated)
            } catch {
                if isActive() && !onSessionError(error) {
                    settings = original
                    saveError = error.localizedDescription
                }
            }
        }
    }
}
