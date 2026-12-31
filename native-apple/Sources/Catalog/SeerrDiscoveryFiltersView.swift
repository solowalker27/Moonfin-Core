import SwiftUI

struct SeerrDiscoveryFiltersView: View {
    let client: SeerrClient
    private let genreAnchor: SeerrGenreBrowseAnchor?
    private let isCurrent: @MainActor () -> Bool
    private let apply: (SeerrKind, SeerrBrowseOptions) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var kind: SeerrKind
    @State private var options: SeerrBrowseOptions
    @State private var loadedGenreKind: SeerrKind?
    @State private var genres: [SeerrDiscoveryGenre] = []
    @State private var languages: [SeerrDiscoveryLanguage] = []
    @State private var loadingLists = true
    @State private var retry = 0

    init(client: SeerrClient, kind: SeerrKind, options: SeerrBrowseOptions,
         apply: @escaping (SeerrBrowseOptions) -> Void) {
        self.init(client: client, kind: kind, options: options, genreAnchor: nil, isCurrent: { true }) {
            _, options in apply(options)
        }
    }

    init(client: SeerrClient, kind: SeerrKind, options: SeerrBrowseOptions, genreAnchor: SeerrGenreBrowseAnchor?,
         isCurrent: @escaping @MainActor () -> Bool, apply: @escaping (SeerrKind, SeerrBrowseOptions) -> Void) {
        self.client = client
        self.genreAnchor = genreAnchor
        self.isCurrent = isCurrent
        self.apply = apply
        _kind = State(initialValue: kind)
        _options = State(initialValue: options)
    }

    private struct ChoiceRequest: Equatable {
        let kind: SeerrKind
        let retry: Int
    }

    private var choiceRequest: ChoiceRequest { .init(kind: kind, retry: retry) }

    private var supportsSelection: Bool {
        genreAnchor?.supports(kind, genres: loadedGenreKind == kind ? genres : []) ?? true
    }

    private var additionalGenres: [SeerrDiscoveryGenre] {
        genres.filter { $0.id != genreAnchor?.id }
    }

    private var resetOptions: SeerrBrowseOptions {
        genreAnchor == nil ? SeerrBrowseOptions() : options.clearingFilters()
    }

    private var sortSelection: Binding<SeerrBrowseOptions.Sort> {
        Binding(get: { options.sort }, set: { sort in
            guard options.sort != sort else { return }
            options.sort = sort
            options.ascending = nil
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                if genreAnchor != nil {
                    Section("Type") {
                        Picker("Type", selection: Binding(get: { kind }, set: selectKind)) {
                            Text("Movies").tag(SeerrKind.movie)
                            Text("TV Shows").tag(SeerrKind.tv)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("seerr.discovery.genre.mediaType")
                        if loadedGenreKind == kind, !supportsSelection {
                            Text("Unavailable")
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("seerr.discovery.genre.unavailable")
                        }
                    }
                }
                Section("Order") {
                    Picker("Sort By", selection: sortSelection) {
                        ForEach(SeerrBrowseOptions.Sort.allCases.filter { kind != .tv || $0 != .revenue }) { sort in
                            Text(sort.name).tag(sort)
                        }
                    }
                    Toggle("Ascending", isOn: Binding(
                        get: { options.ascending ?? options.sort.defaultsToAscending },
                        set: { options.ascending = $0 }
                    ))
                }

                Section("Filters") {
                    if !additionalGenres.isEmpty {
                        filterGroup("Genres") {
                            ForEach(additionalGenres) { genre in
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
                    } else if (genreAnchor == nil ? genres.isEmpty : loadedGenreKind == nil) || languages.isEmpty {
                        Button("Retry Filter Choices", systemImage: "arrow.clockwise") { retry += 1 }
                    }
                }
                Button("Reset Filters", role: .destructive) { options = resetOptions }
                    .disabled(options == resetOptions)
            }
            .navigationTitle("Sort and Filter")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        guard isCurrent(), supportsSelection else { return }
                        apply(kind, options)
                        dismiss()
                    }
                    .disabled(!isCurrent() || !supportsSelection)
                    .accessibilityIdentifier("seerr.discovery.filters.apply")
                }
            }
            .task(id: choiceRequest) { await loadFilterChoices(choiceRequest) }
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

    private func selectKind(_ kind: SeerrKind) {
        guard self.kind != kind, isCurrent() else { return }
        self.kind = kind
        options = options.changingMediaKind(to: kind)
        loadedGenreKind = nil
        genres = []
        loadingLists = true
    }

    private func loadFilterChoices(_ request: ChoiceRequest) async {
        guard isCurrent() else { return }
        loadingLists = true
        defer { if !Task.isCancelled, request == choiceRequest { loadingLists = false } }
        async let genreResult = try? client.send(.discoveryGenres(kind: request.kind), as: [SeerrDiscoveryGenre].self)
        async let languageResult = loadLanguages()
        let (fetchedGenres, fetchedLanguages) = await (genreResult, languageResult)
        guard !Task.isCancelled, isCurrent(), request == choiceRequest else { return }
        if let fetchedGenres {
            var seen = Set<Int>()
            genres = fetchedGenres.filter {
                $0.id > 0 && (genreAnchor == nil || !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    && seen.insert($0.id).inserted
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            loadedGenreKind = request.kind
        }
        if let fetchedLanguages {
            var seen = Set<String>()
            languages = fetchedLanguages.filter { !$0.isoCode.isEmpty && seen.insert($0.isoCode).inserted }
                .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        }
    }

    private func loadLanguages() async -> [SeerrDiscoveryLanguage]? {
        guard genreAnchor == nil || languages.isEmpty else { return nil }
        return try? await client.send(.discoveryLanguages, as: [SeerrDiscoveryLanguage].self)
    }
}
