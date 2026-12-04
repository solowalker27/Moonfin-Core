import SwiftUI

struct NativeMediaBarSourceView: View {
    let accounts: Accounts
    let session: ServerSession
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(\.dismiss) private var dismiss
    @AppStorage(NativeMediaBarPreferences.storageKey) private var mediaBarData = Data()
    @State private var settings: NativeMediaBarSourceSettings
    @State private var libraries: [MediaItem]?
    @State private var couldNotLoad = false

    init(accounts: Accounts, session: ServerSession, settings: NativeMediaBarSourceSettings) {
        self.accounts = accounts
        self.session = session
        _settings = State(initialValue: settings)
    }

    var body: some View {
        List {
            Section {
                Picker("Source", selection: $settings.source) {
                    ForEach(NativeMediaBarSourceSettings.Source.allCases, id: \.self) { source in
                        source.title.tag(source)
                    }
                }
                #if os(iOS)
                .pickerStyle(.menu)
                #endif
                .accessibilityIdentifier("settings.mediaBar.source")
                if settings.source == .newReleases {
                    Picker("Release Window", selection: $settings.releaseDays) {
                        ForEach(NativeMediaBarSourceSettings.ReleaseDays.allCases, id: \.self) { days in
                            Text("Last \(days.rawValue) days").tag(days)
                        }
                    }
                    #if os(iOS)
                    .pickerStyle(.menu)
                    #endif
                    .accessibilityIdentifier("settings.mediaBar.releaseWindow")
                }
                Picker("Content", selection: $settings.content) {
                    ForEach(NativeMediaBarSourceSettings.Content.allCases, id: \.self) { content in
                        content.title.tag(content)
                    }
                }
                #if os(iOS)
                .pickerStyle(.menu)
                #endif
                .accessibilityIdentifier("settings.mediaBar.content")
            }
            Section {
                if couldNotLoad {
                    Button("Retry Loading Libraries") { Task { await loadLibraries() } }
                } else if let libraries {
                    let eligible = libraries.filter { !settings.itemTypes(in: $0).isEmpty }
                    if eligible.isEmpty {
                        Text("No eligible libraries").foregroundStyle(.secondary)
                    }
                    ForEach(eligible) { library in
                        Button {
                            if !settings.libraryIDs.insert(library.id).inserted { settings.libraryIDs.remove(library.id) }
                        } label: {
                            HStack {
                                Text(library.name)
                                Spacer()
                                if settings.libraryIDs.contains(library.id) { Image(systemName: "checkmark").accessibilityHidden(true) }
                            }
                        }
                        .accessibilityAddTraits(settings.libraryIDs.contains(library.id) ? [.isSelected] : [])
                        .accessibilityIdentifier("settings.mediaBar.library.\(library.id)")
                    }
                } else {
                    ProgressView("Loading Libraries")
                }
            } header: {
                Text("Libraries")
            }
            Section {
                NavigationLink {
                    NativeMediaBarCollectionPicker(accounts: accounts, session: session, selection: $settings.collectionIDs)
                } label: {
                    LabeledContent("Collections") {
                        if !settings.collectionIDs.isEmpty {
                            Text("\(settings.collectionIDs.count) selected")
                        }
                    }
                }
                .accessibilityIdentifier("settings.mediaBar.collections")
            } footer: {
                Text("When you leave libraries and collections unselected, Moonfin uses all eligible libraries.")
            }
        }
        .navigationTitle("Media Bar Sources")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Save", action: save)
                    .accessibilityIdentifier("settings.mediaBar.sources.save")
            }
        }
        .task(id: session) { await loadLibraries() }
    }

    private func save() {
        guard accounts.active == session, !kidsModePolicy.enabled else { return }
        var preferences = NativeMediaBarPreferences(data: mediaBarData)
        preferences.setSourceSettings(settings, for: session.accountID)
        mediaBarData = preferences.data
        dismiss()
    }

    private func loadLibraries() async {
        guard accounts.active == session, !kidsModePolicy.enabled else { return }
        couldNotLoad = false
        do {
            let available = try await MediaServer(session: session).navigationLibraries()
            guard !Task.isCancelled, accounts.active == session else { return }
            libraries = NativeMediaBarSourceSettings.eligibleLibraries(in: available)
        } catch {
            guard !Task.isCancelled, accounts.active == session else { return }
            couldNotLoad = true
        }
    }
}

private struct NativeMediaBarCollectionPicker: View {
    let accounts: Accounts
    let session: ServerSession
    @Binding var selection: Set<String>
    @State private var collections: [MediaItem]?
    @State private var couldNotLoad = false
    @State private var search = ""

    var body: some View {
        List {
            if couldNotLoad {
                Button("Retry Loading Collections") { Task { await loadCollections() } }
            } else if let collections {
                if collections.isEmpty {
                    Text("No collections").foregroundStyle(.secondary)
                }
                let visible = search.isEmpty ? collections : collections.filter { $0.name.localizedStandardContains(search) }
                ForEach(visible) { collection in
                    Button {
                        guard accounts.active == session else { return }
                        if !selection.insert(collection.id).inserted { selection.remove(collection.id) }
                    } label: {
                        HStack {
                            Text(collection.name)
                            Spacer()
                            if selection.contains(collection.id) { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }
                    }
                    .accessibilityAddTraits(selection.contains(collection.id) ? [.isSelected] : [])
                    .accessibilityIdentifier("settings.mediaBar.collection.\(collection.id)")
                }
                if collections.count == NativeMediaBarQuery.collectionLimit {
                    Text("Showing the first \(NativeMediaBarQuery.collectionLimit) collections.").foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Loading Collections")
            }
        }
        .navigationTitle("Collections")
        .searchable(text: $search, prompt: "Search Collections")
        .task(id: session) { await loadCollections() }
    }

    private func loadCollections() async {
        guard accounts.active == session else { return }
        couldNotLoad = false
        do {
            let available = try await MediaServer(session: session).mediaBarCollections()
            guard !Task.isCancelled, accounts.active == session else { return }
            collections = available
        } catch {
            guard !Task.isCancelled, accounts.active == session else { return }
            couldNotLoad = true
        }
    }
}

private extension NativeMediaBarSourceSettings.Source {
    var title: Text {
        switch self {
        case .random: Text("Random")
        case .recentlyAdded: Text("Recently Added")
        case .recentlyReleased: Text("Recently Released")
        case .newReleases: Text("New Releases")
        }
    }
}

private extension NativeMediaBarSourceSettings.Content {
    var title: Text {
        switch self {
        case .both: Text("Movies and TV Shows")
        case .movies: Text("Movies")
        case .tvShows: Text("TV Shows")
        }
    }
}
