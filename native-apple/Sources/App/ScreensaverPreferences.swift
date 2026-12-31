import SwiftUI

struct ScreensaverPreferences: DynamicProperty {
    @AppStorage("screensaver.enabled") var enabled = ScreensaverConfiguration().enabled
    @AppStorage(ScreensaverContext.audioPreferenceKey) var duringAudio = false
    @AppStorage("screensaver.delay") var delay = ScreensaverDelay.five
    #if os(tvOS)
    @AppStorage(TVSleepPreferences.storageKey) private var tvSleepData = Data()

    func tvSleepDelay(for profile: String) -> TVSleepDelay {
        TVSleepPreferences(data: tvSleepData).delay(for: profile)
    }

    func tvSleepSelection(for profile: String) -> Binding<TVSleepDelay> {
        Binding {
            tvSleepDelay(for: profile)
        } set: { delay in
            var settings = TVSleepPreferences(data: tvSleepData)
            settings.setDelay(delay, for: profile)
            tvSleepData = settings.data
        }
    }
    #endif
    @AppStorage("screensaver.backdrop") var backdrop = ScreensaverBackdrop.library
    @AppStorage("screensaver.component") var component = ScreensaverComponent.logo
    @AppStorage("screensaver.movement") var movement = ScreensaverMovement.moderate
    @AppStorage("screensaver.size") var size = ScreensaverSize.medium
    @AppStorage("screensaver.position") var position = ScreensaverPosition.bottomRight
    @AppStorage("screensaver.artwork") var artwork = ScreensaverArtwork.moviesAndShows
    @AppStorage("screensaver.dimming") var dimming = 30

    var configuration: ScreensaverConfiguration {
        ScreensaverConfiguration(enabled: enabled, delay: delay, backdrop: backdrop, component: component,
                                  movement: movement, size: size, position: position, artwork: artwork, dimming: dimming)
    }
}

struct ScreensaverSettingsView: View {
    let preview: () -> Void
    var server: MediaServer? = nil
    let viewerIsCurrent: () -> Bool
    private var preferences = ScreensaverPreferences()

    var body: some View {
        Form {
            Section {
                Button("Preview Screensaver", systemImage: "play.rectangle") { preview() }
                    .accessibilityIdentifier("screensaver.preview")
                Toggle("Start Automatically", isOn: preferences.$enabled)
                    .accessibilityIdentifier("screensaver.enabled")
                if preferences.enabled {
                    Toggle("During Audio Playback", isOn: preferences.$duringAudio)
                        .accessibilityIdentifier("screensaver.duringAudio")
                    Picker("Idle Delay", selection: preferences.$delay) {
                        ForEach(ScreensaverDelay.allCases) { delay in
                            Text(Duration.seconds(delay.seconds).formatted(.units(allowed: [.minutes]))).tag(delay)
                        }
                    }
                    .accessibilityIdentifier("screensaver.delay")
                }
            }
            #if os(tvOS)
            Section {
                let profile = server?.session.accountID ?? "demo"
                let selection = preferences.tvSleepSelection(for: profile)
                NavigationLink {
                    TVSleepDelayOptions(delay: selection)
                } label: {
                    LabeledContent("Let TV Sleep After") { selection.wrappedValue.title }
                }
                .accessibilityIdentifier("screensaver.sleepAfterIdle")
            } footer: {
                Text("After this long without a button press, hand the screen back to your Apple TV's own screensaver and sleep setting. Moonfin stays open, so you pick up right where you left off.")
            }
            #endif
            Section("Appearance") {
                Picker("Backdrop", selection: preferences.$backdrop) {
                    ForEach(ScreensaverBackdrop.allCases) { Text($0.rawValue).tag($0) }
                }
                if preferences.backdrop == .library {
                    Picker("Library Artwork", selection: preferences.$artwork) {
                        ForEach(ScreensaverArtwork.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if let server {
                        NavigationLink {
                            ScreensaverArtworkFilters(server: server, viewerIsCurrent: viewerIsCurrent)
                        } label: {
                            Label("Artwork Filters", systemImage: "line.3.horizontal.decrease")
                        }
                        .accessibilityIdentifier("screensaver.artworkFilters")
                    }
                }
                Picker("Backdrop Dimming", selection: preferences.$dimming) {
                    ForEach(Array(stride(from: 0, through: 90, by: 10)), id: \.self) { dimming in
                        Text(dimming == 0 ? "Off" : (Double(dimming) / 100).formatted(.percent)).tag(dimming)
                    }
                }
                Picker("Component", selection: preferences.$component) {
                    ForEach(ScreensaverComponent.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
                if preferences.component != .none {
                    Picker("Movement", selection: preferences.$movement) {
                        ForEach(ScreensaverMovement.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if preferences.movement == .stationary {
                        Picker("Position", selection: preferences.$position) {
                            ForEach(ScreensaverPosition.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                        }
                        .accessibilityValue(Text(LocalizedStringKey(preferences.position.rawValue)))
                    }
                    Picker("Size", selection: preferences.$size) {
                        ForEach(ScreensaverSize.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
            }
        }
        .navigationTitle("Screensaver")
    }
}

#if os(tvOS)
private extension TVSleepDelay {
    var title: Text {
        if let seconds {
            Text(Duration.seconds(seconds).formatted(.units(allowed: [.minutes])))
        } else {
            Text("Off")
        }
    }
}

private struct TVSleepDelayOptions: View {
    @Binding var delay: TVSleepDelay

    var body: some View {
        List {
            ForEach(TVSleepDelay.allCases) { choice in
                Button {
                    delay = choice
                } label: {
                    HStack {
                        choice.title
                        Spacer()
                        if choice == delay {
                            Image(systemName: "checkmark").accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityIdentifier("screensaver.sleepAfterIdle.\(choice.rawValue)")
                .accessibilityAddTraits(choice == delay ? .isSelected : [])
            }
        }
        .navigationTitle("Let TV Sleep After")
    }
}
#endif

private struct ScreensaverArtworkFilters: View {
    let server: MediaServer
    let viewerIsCurrent: () -> Bool
    @AppStorage(ScreensaverArtworkRules.storageKey) private var stored = Data()
    @State private var libraries: [MediaItem]?
    @State private var collections: [MediaItem]?

    private var account: String { server.session.accountID }
    private var rules: ScreensaverArtworkRules { ScreensaverArtworkRules.read(for: account, in: stored) }

    var body: some View {
        Form {
            Section("Titles") {
                if ScreensaverArtworkClient(server: server).supportsMaximumAge {
                    Picker("Max Age Rating", selection: setting(\.maximumAge)) {
                        ForEach(ScreensaverMaximumAge.allCases) { age in
                            maximumAgeLabel(age)
                                .tag(age)
                                .accessibilityIdentifier("screensaver.maximumAge.\(age.rawValue)")
                        }
                    }
                    .accessibilityValue(maximumAgeLabel(rules.maximumAge))
                    .accessibilityIdentifier("screensaver.maximumAge")
                }
                Toggle("Require Content Rating", isOn: setting(\.requireRating))
                excludedGenresChoice
            }
            if let libraries { sources(libraries, title: "Libraries") }
            if let collections { sources(collections, title: "Collections") }
            if libraries == nil || collections == nil { ProgressView("Loading Artwork Sources") }
        }
        .navigationTitle("Artwork Filters")
        .task {
            async let catalog = try? server.page(.libraries).items
            async let lists = try? LibraryListsClient(server: server).lists(.collection)
            let (loadedLibraries, loadedCollections) = await (catalog, lists)
            guard !Task.isCancelled else { return }
            libraries = (loadedLibraries ?? []).filter { ["movies", "tvshows", nil, ""].contains($0.collectionType) }
            collections = loadedCollections ?? []
        }
    }

    @ViewBuilder private var excludedGenresChoice: some View {
        #if os(tvOS)
        if server.session.kind == .jellyfin {
            NavigationLink {
                TVScreensaverExcludedGenres(server: server, viewerIsCurrent: viewerIsCurrent)
            } label: {
                Label("Excluded Genres", systemImage: "line.3.horizontal.decrease")
            }
            .accessibilityIdentifier("screensaver.excludedGenres")
            .disabled(!viewerIsCurrent())
        } else {
            customGenreNames
        }
        #else
        customGenreNames
        #endif
    }

    private var customGenreNames: some View {
        TextField("Excluded Genres", text: setting(\.excludedGenres), prompt: Text("Separate genres with commas"))
            .accessibilityIdentifier("screensaver.excludedGenres")
    }

    @ViewBuilder private func sources(_ items: [MediaItem], title: String) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    Toggle(item.name, isOn: Binding(get: { rules.parents.contains(item.id) }, set: { selected in
                        var updated = rules
                        if selected { updated.parents.insert(item.id) }
                        else { updated.parents.remove(item.id) }
                        stored = ScreensaverArtworkRules.save(updated, for: account, in: stored)
                    }))
                    .accessibilityIdentifier("screensaver.source.\(item.id)")
                }
            } header: {
                Text(title)
            } footer: {
                Text("All available sources are used when none are selected.")
            }
        }
    }

    private func setting<Value>(_ key: WritableKeyPath<ScreensaverArtworkRules, Value>) -> Binding<Value> {
        Binding(get: { rules[keyPath: key] }, set: { new in
            var updated = rules
            updated[keyPath: key] = new
            stored = ScreensaverArtworkRules.save(updated, for: account, in: stored)
        })
    }

    private func maximumAgeLabel(_ age: ScreensaverMaximumAge) -> Text {
        age == .any ? Text("Any") : Text("\(age.rawValue)+")
    }
}

#if os(tvOS)
private struct TVScreensaverExcludedGenres: View {
    let server: MediaServer
    let viewerIsCurrent: () -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @AppStorage(ScreensaverArtworkRules.storageKey) private var stored = Data()
    @State private var options: [GenreCategory]?
    @State private var draft: Set<String> = []
    @State private var failed = false
    @State private var loadID = UUID()

    var body: some View {
        Form {
            if !viewerIsCurrent() || failed {
                ContentUnavailableView {
                    Label("Genres Unavailable", systemImage: "wifi.exclamationmark")
                } actions: {
                    if viewerIsCurrent() {
                        Button("Try Again") {
                            failed = false
                            loadID = UUID()
                        }
                    }
                }
                .accessibilityIdentifier("screensaver.genre.error")
            } else if let options {
                if options.isEmpty {
                    ContentUnavailableView("No Genres", systemImage: "square.grid.2x2")
                } else {
                    Section {
                        ForEach(options) { genre in
                            let key = ScreensaverArtworkRules.genreKey(genre.name)
                            let selected = draft.contains(key)
                            Button {
                                guard viewerIsCurrent() else { return }
                                if selected { draft.remove(key) }
                                else { draft.insert(key) }
                            } label: {
                                Label {
                                    Text(genre.name)
                                } icon: {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .accessibilityHidden(true)
                                }
                            }
                            .accessibilityLabel(genre.name)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("screensaver.genre.\(genre.id)")
                        }
                    }
                    Button("Apply") { apply(options) }
                        .accessibilityIdentifier("screensaver.genre.apply")
                }
            } else {
                ProgressView("Loading Genres")
            }
        }
        .navigationTitle("Excluded Genres")
        .task(id: loadID) { await loadOptions() }
    }

    private var account: String { server.session.accountID }

    private func loadOptions() async {
        guard viewerIsCurrent(), server.session.kind == .jellyfin,
              !server.session.userID.isEmpty, !server.session.token.isEmpty else { return }
        do {
            let genres = try await GenreBrowser(server: server).genres(parentID: nil, scope: .moviesAndShows)
            guard !Task.isCancelled, viewerIsCurrent() else { return }
            let sorted = genres.sorted {
                $0.name.compare($1.name, options: [.caseInsensitive, .diacriticInsensitive, .numeric], locale: locale)
                    == .orderedAscending
            }
            var seen = Set<String>()
            options = sorted.filter {
                let name = $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return !name.isEmpty && seen.insert(ScreensaverArtworkRules.genreKey(name)).inserted
            }
            let rules = ScreensaverArtworkRules.read(for: account, in: stored)
            draft = Set(rules.excludedGenreNames.map(ScreensaverArtworkRules.genreKey))
        } catch {
            if !Task.isCancelled, viewerIsCurrent() { failed = true }
        }
    }

    private func apply(_ options: [GenreCategory]) {
        guard viewerIsCurrent() else { return }
        var rules = ScreensaverArtworkRules.read(for: account, in: stored)
        rules.updateExcludedGenres(available: options.map(\.name), selected: draft)
        stored = ScreensaverArtworkRules.save(rules, for: account, in: stored)
        dismiss()
    }
}
#endif
