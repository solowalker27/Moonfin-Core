import SwiftUI

struct SeerrDiscoveryFiltersView: View {
    let client: SeerrClient
    let kind: SeerrKind
    let apply: (SeerrBrowseOptions) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var options: SeerrBrowseOptions
    @State private var genres: [SeerrDiscoveryGenre] = []
    @State private var languages: [SeerrDiscoveryLanguage] = []
    @State private var loadingLists = true
    @State private var retry = 0

    init(client: SeerrClient, kind: SeerrKind, options: SeerrBrowseOptions,
         apply: @escaping (SeerrBrowseOptions) -> Void) {
        self.client = client
        self.kind = kind
        self.apply = apply
        _options = State(initialValue: options)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Order") {
                    Picker("Sort By", selection: $options.sort) {
                        ForEach(SeerrBrowseOptions.Sort.allCases.filter { kind != .tv || $0 != .revenue }) { sort in
                            Text(sort.name).tag(sort)
                        }
                    }
                    .onChange(of: options.sort) { _, _ in options.ascending = nil }
                    Toggle("Ascending", isOn: Binding(
                        get: { options.ascending ?? options.sort.defaultsToAscending },
                        set: { options.ascending = $0 }
                    ))
                }

                Section("Filters") {
                    if !genres.isEmpty {
                        filterGroup("Genres") {
                            ForEach(genres) { genre in
                                Toggle(genre.name, isOn: selection(genre.id, values: $options.genreIDs))
                                    .accessibilityIdentifier("seerr.genre.\(genre.id)")
                            }
                        }
                    }
                    if !languages.isEmpty {
                        Picker("Original Language", selection: $options.language) {
                            Text("Any Language").tag("")
                            ForEach(languages) { language in
                                Text(language.label).tag(language.isoCode)
                            }
                        }
                    }
                    if kind == .tv {
                        filterGroup("Series Status") {
                            ForEach(SeerrBrowseOptions.TVStatus.allCases) { status in
                                Toggle(status.title, isOn: selection(status, values: $options.tvStatuses))
                            }
                        }
                    }
                    Picker("Release Date", selection: $options.releaseWindow) {
                        ForEach(SeerrBrowseOptions.ReleaseWindow.allCases) { window in
                            Text(window.title).tag(window)
                        }
                    }
                    Picker("Runtime", selection: $options.runtime) {
                        ForEach(SeerrBrowseOptions.Runtime.allCases) { runtime in
                            Text(runtime.title).tag(runtime)
                        }
                    }
                    Picker("Minimum Rating", selection: $options.minimumRating) {
                        Text("Any Rating").tag(nil as Int?)
                        ForEach(5...9, id: \.self) { rating in
                            Text("\(rating)+").tag(Optional(rating))
                        }
                    }
                    Picker("Minimum Votes", selection: $options.minimumVotes) {
                        Text("Any Vote Count").tag(nil as Int?)
                        ForEach([50, 100, 250, 500, 1_000], id: \.self) { votes in
                            Text("\(votes)+").tag(Optional(votes))
                        }
                    }
                    if loadingLists {
                        ProgressView("Loading Filter Choices")
                    } else if genres.isEmpty || languages.isEmpty {
                        Button("Retry Filter Choices", systemImage: "arrow.clockwise") { retry += 1 }
                    }
                }
                Button("Reset Filters", role: .destructive) { options = SeerrBrowseOptions() }
                    .disabled(options == SeerrBrowseOptions())
            }
            .navigationTitle("Sort and Filter")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        apply(options)
                        dismiss()
                    }
                    .accessibilityIdentifier("seerr.discovery.filters.apply")
                }
            }
            .task(id: retry) { await loadFilterChoices() }
        }
    }

    @ViewBuilder
    private func filterGroup<Content: View>(_ title: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(tvOS)
        NavigationLink(title) {
            List { content() }
                .navigationTitle(title)
        }
        #else
        DisclosureGroup(title, content: content)
        #endif
    }

    private func selection<Value: Hashable>(_ value: Value, values: Binding<Set<Value>>) -> Binding<Bool> {
        Binding(
            get: { values.wrappedValue.contains(value) },
            set: { enabled in
                if enabled { values.wrappedValue.insert(value) } else { values.wrappedValue.remove(value) }
            }
        )
    }

    private func loadFilterChoices() async {
        loadingLists = true
        defer { if !Task.isCancelled { loadingLists = false } }
        async let genreResult = try? client.send(.discoveryGenres(kind: kind), as: [SeerrDiscoveryGenre].self)
        async let languageResult = try? client.send(.discoveryLanguages, as: [SeerrDiscoveryLanguage].self)
        let (fetchedGenres, fetchedLanguages) = await (genreResult, languageResult)
        guard !Task.isCancelled else { return }
        if let fetchedGenres {
            var seen = Set<Int>()
            genres = fetchedGenres.filter { $0.id > 0 && seen.insert($0.id).inserted }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        if let fetchedLanguages {
            var seen = Set<String>()
            languages = fetchedLanguages.filter { !$0.isoCode.isEmpty && seen.insert($0.isoCode).inserted }
                .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        }
    }
}
