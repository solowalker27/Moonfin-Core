import SwiftUI

struct NativeMediaBarSourceView: View {
    let accounts: Accounts
    let session: ServerSession
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(\.dismiss) private var dismiss
    @AppStorage(NativeMediaBarPreferences.storageKey) private var mediaBarData = Data()
    @AppStorage(HomeLayout.storageKey) private var homeLayoutData = Data()
    @State private var settings: NativeMediaBarSourceSettings
    @State private var libraries: [MediaItem]?
    @State private var couldNotLoad = false
    @State private var availableLists: (MoonbaseFeatureContext, [ExternalChart])?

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
                if settings.source == .newReleases || NativeMediaBarPreferences(data: mediaBarData).showsReleaseBadges(for: session.accountID) {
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
                Picker("Title Count", selection: $settings.itemCount) {
                    ForEach(NativeMediaBarSourceSettings.ItemCount.allCases, id: \.self) { count in
                        Text(count.rawValue, format: .number.grouping(.never)).tag(count)
                    }
                }
                #if os(iOS)
                .pickerStyle(.menu)
                #endif
                .accessibilityIdentifier("settings.mediaBar.count")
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
                if let availableLists, !availableLists.1.isEmpty {
                    NavigationLink {
                        NativeMediaBarExternalListPicker(accounts: accounts, context: availableLists.0,
                                                         charts: availableLists.1, selection: $settings.externalChartIDs)
                    } label: {
                        LabeledContent("External Lists") {
                            if !settings.externalChartIDs.isEmpty {
                                Text("\(settings.externalChartIDs.count) selected")
                            }
                        }
                    }
                    .accessibilityIdentifier("settings.mediaBar.externalLists")
                }
            } footer: {
                Text("When you leave sources unselected, Moonfin uses all eligible libraries.")
            }
            Section {
                NavigationLink {
                    NativeMediaBarGenrePicker(accounts: accounts, session: session, selection: $settings.excludedGenres)
                } label: {
                    LabeledContent("Excluded Genres") {
                        if !settings.excludedGenres.isEmpty {
                            Text("\(settings.excludedGenres.count) excluded")
                        }
                    }
                }
                .accessibilityIdentifier("settings.mediaBar.excludedGenres")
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
        .task(id: session) { await loadExternalLists() }
    }

    private func save() {
        guard accounts.active == session, !kidsModePolicy.enabled else { return }
        var preferences = NativeMediaBarPreferences(data: mediaBarData)
        preferences.setSourceSettings(settings, for: session.accountID)
        mediaBarData = preferences.data
        dismiss()
    }

    private func loadExternalLists() async {
        guard accounts.active == session, !kidsModePolicy.enabled,
              let context = accounts.featureMoonbaseContext(for: session) else { return }
        let status = try? await ExternalChartsClient(context: context).availability()
        guard !Task.isCancelled, accounts.active == session, let status else { return }
        let custom = HomeLayout(data: homeLayoutData).externalRows(accountID: session.accountID).map(\.chart)
        availableLists = (context, (ExternalChart.catalog + custom).filter { $0.isAvailable(status, kidsMode: kidsModePolicy) })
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

private struct NativeMediaBarGenrePicker: View {
    let accounts: Accounts
    let session: ServerSession
    @Binding var selection: Set<String>
    @State private var genres: [String]?
    @State private var couldNotLoad = false
    @State private var search = ""

    var body: some View {
        List {
            if couldNotLoad {
                Button("Retry Loading Genres") { Task { await loadGenres() } }
            } else if let genres {
                if genres.isEmpty { Text("No genres").foregroundStyle(.secondary) }
                let visible = search.isEmpty ? genres : genres.filter { $0.localizedStandardContains(search) }
                ForEach(visible, id: \.self) { name in
                    Button {
                        guard accounts.active == session else { return }
                        if !selection.insert(name).inserted { selection.remove(name) }
                    } label: {
                        HStack {
                            Text(name)
                            Spacer()
                            if selection.contains(name) { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }
                    }
                    .accessibilityAddTraits(selection.contains(name) ? [.isSelected] : [])
                    .accessibilityIdentifier("settings.mediaBar.genre.\(name)")
                }
            } else {
                ProgressView("Loading Genres")
            }
        }
        .navigationTitle("Excluded Genres")
        .searchable(text: $search, prompt: "Search Genres")
        .task(id: session) { await loadGenres() }
    }

    private func loadGenres() async {
        guard accounts.active == session else { return }
        couldNotLoad = false
        do {
            let available = try await MediaServer(session: session).mediaBarGenreNames()
            guard !Task.isCancelled, accounts.active == session else { return }
            genres = available
        } catch {
            guard !Task.isCancelled, accounts.active == session else { return }
            couldNotLoad = true
        }
    }
}

private struct NativeMediaBarExternalListPicker: View {
    let accounts: Accounts
    let context: MoonbaseFeatureContext
    let charts: [ExternalChart]
    @Binding var selection: Set<String>
    @State private var search = ""

    var body: some View {
        List {
            ForEach(ExternalChart.Group.allCases) { group in
                let visible = charts.filter {
                    $0.group == group && (search.isEmpty || $0.title.localizedStandardContains(search))
                }
                if !visible.isEmpty {
                    Section(LocalizedStringKey(group.rawValue)) {
                        ForEach(visible) { chart in
                            Button {
                                guard accounts.active == context.session else { return }
                                if !selection.insert(chart.id).inserted { selection.remove(chart.id) }
                            } label: {
                                HStack {
                                    Text(LocalizedStringKey(chart.title))
                                    Spacer()
                                    if selection.contains(chart.id) { Image(systemName: "checkmark").accessibilityHidden(true) }
                                }
                            }
                            .accessibilityAddTraits(selection.contains(chart.id) ? [.isSelected] : [])
                            .accessibilityIdentifier("settings.mediaBar.externalList.\(chart.id)")
                        }
                    }
                }
            }
        }
        .navigationTitle("External Lists")
        .searchable(text: $search, prompt: "Search External Lists")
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
