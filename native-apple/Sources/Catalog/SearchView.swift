import SwiftUI

struct SearchView: View {
    let catalog: CatalogModel
    let open: (MediaItem) -> Void
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var query = ""
    @State private var results: [MediaItem] = []
    @State private var error: String?
    @State private var loading = false
    @State private var smartAvailability: NativeSmartSearch.Availability?
    @State private var smartResults: NativeSmartSearchResult?
    @State private var answeredTerm: String?
    @State private var seerrStatus: SeerrAccountStatus?
    @AppStorage(NativeSearchHistory.storageKey) private var savedSearches = Data()

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var accountID: String { catalog.server?.session.accountID ?? "demo" }
    private var history: [String] {
        kidsModePolicy.enabled ? [] : NativeSearchHistory(data: savedSearches).recent(for: accountID)
    }
    private var smartAllowed: Bool { !kidsModePolicy.enabled && smartAvailability?.enabled == true }

    private struct SmartQuery: Equatable {
        let term: String
        let allowed: Bool
    }

    var body: some View {
        let supplemented = answeredTerm == term && smartAllowed ? smartResults : nil
        let relevant = kidsModePolicy.visibleItems(supplemented?.items ?? [])
        let relevantIDs = Set(relevant.map(\.id))
        let visibleResults = kidsModePolicy.visibleItems(results).filter { !relevantIDs.contains($0.id) }
        let seerrResults = seerrStatus?.authenticated == true && !kidsModePolicy.enabled ? supplemented?.seerr ?? [] : []
        Group {
            if term.isEmpty {
                if history.isEmpty {
                    ContentUnavailableView("Search Your Libraries", systemImage: "magnifyingglass", description: Text("Find movies, shows, artists, and more."))
                } else {
                    recentSearches
                }
            } else if relevant.isEmpty && seerrResults.isEmpty && loading {
                ProgressView("Searching")
            } else if relevant.isEmpty && seerrResults.isEmpty, let error {
                ContentUnavailableView("Search Unavailable", systemImage: "wifi.exclamationmark", description: Text(error))
            } else if relevant.isEmpty && visibleResults.isEmpty && seerrResults.isEmpty {
                ContentUnavailableView.search(text: term)
                    .accessibilityIdentifier("catalog.search.empty")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if !relevant.isEmpty { grid(relevant, title: "Smart Search") }
                        if !visibleResults.isEmpty { grid(visibleResults, title: relevant.isEmpty ? nil : "Library Results") }
                        if let server = catalog.server, !seerrResults.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Smart Search on Seerr").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                                ForEach(seerrResults) { title in
                                    NavigationLink {
                                        SeerrTitleView(client: SeerrClient(server: server), initial: title)
                                    } label: {
                                        Label(title.name, systemImage: title.kind == .tv ? "tv" : "film")
                                    }
                                }
                            }
                        }
                    }
                    .padding(CatalogLayout.inset)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .navigationTitle("Search")
        #if os(tvOS)
        .searchable(text: $query, prompt: "Movies, shows, artists")
        #else
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Movies, shows, artists")
        #endif
        .task(id: term) { await search(term) }
        .task(id: kidsModePolicy.enabled) { await checkSmartSearch() }
        .task(id: SmartQuery(term: term, allowed: smartAllowed)) { await smartSearch(term) }
        .onSubmit(of: .search) { remember(term) }
    }

    private var recentSearches: some View {
        List {
            Section("Recent Searches") {
                ForEach(history, id: \.self) { previous in
                    Button(previous, systemImage: "clock") { query = previous; remember(previous) }
                }
                Button("Clear Recent Searches", systemImage: "trash") {
                    var saved = NativeSearchHistory(data: savedSearches)
                    saved.clear(accountID: accountID)
                    savedSearches = saved.data
                }
            }
        }
    }

    private func grid(_ items: [MediaItem], title: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title { Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: CatalogLayout.gridMinimum), spacing: CatalogLayout.spacing, alignment: .top)], spacing: 22) {
                ForEach(items) { item in
                    MediaTile(catalog: catalog, item: item) { selection in
                        remember(term)
                        open(selection)
                    }
                }
            }
        }
    }

    private func remember(_ term: String) {
        guard !kidsModePolicy.enabled else { return }
        var saved = NativeSearchHistory(data: savedSearches)
        saved.add(term, accountID: accountID)
        savedSearches = saved.data
    }

    private func checkSmartSearch() async {
        guard !kidsModePolicy.enabled, let server = catalog.server else {
            smartAvailability = nil
            seerrStatus = nil
            return
        }
        let availability = await NativeSmartSearch(server: server).availability()
        guard !Task.isCancelled else { return }
        smartAvailability = availability
        if availability?.seerrEnabled == true {
            let status = try? await SeerrClient(server: server).send(.status, as: SeerrAccountStatus.self)
            if !Task.isCancelled { seerrStatus = status }
        }
    }

    private func smartSearch(_ query: String) async {
        smartResults = nil
        answeredTerm = nil
        guard smartAllowed, NativeSmartSearch.shouldSearch(query), let server = catalog.server else { return }
        do {
            try await Task.sleep(for: .milliseconds(400))
            let result = try await NativeSmartSearch(server: server).search(query)
            try Task.checkCancellation()
            guard query == term, smartAllowed else { return }
            smartResults = result
            answeredTerm = query
        } catch {}
    }

    private func search(_ term: String) async {
        error = nil
        loading = !term.isEmpty
        results = []
        guard !term.isEmpty else { return }
        defer { if !Task.isCancelled { loading = false } }
        do {
            if !catalog.isDemo { try await Task.sleep(for: .milliseconds(250)) }
            let items = try await catalog.search(term)
            try Task.checkCancellation()
            results = items
        } catch where Task.isCancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }
}
