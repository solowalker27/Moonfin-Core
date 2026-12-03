import SwiftUI

struct SearchView: View {
    let catalog: CatalogModel
    let accounts: Accounts
    let open: (MediaItem) -> Void
    var remoteInput: RemoteSearchInput? = nil
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var query = ""
    @State private var responses: [NativeSearchSections.Phase: NativeSearchSections.Response] = [:]
    @State private var loadedQuery: SearchQuery?
    @State private var selectedCategory: NativeSearchSections.Category?
    @State private var selectedLibraryID: String?
    @State private var channelLineups = SearchChannelLineups()
    @State private var error: String?
    @State private var foreignSelection: FederatedSearch.Hit?
    @State private var pending = Set<NativeSearchSections.Phase>()
    @State private var smartAvailability: NativeSmartSearch.Availability?
    @State private var smartResults: NativeSmartSearchResult?
    @State private var answeredTerm: String?
    @State private var seerrStatus: SeerrAccountStatus?
    @AppStorage(NativeSearchHistory.storageKey) private var savedSearches = Data()
    @AppStorage("searchOtherOpenServers") private var searchOtherOpenServers = false

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var accountID: String { catalog.server?.session.accountID ?? "demo" }
    private var history: [String] {
        kidsModePolicy.enabled ? [] : NativeSearchHistory(data: savedSearches).recent(for: accountID)
    }
    private var smartAllowed: Bool { scopedLibrary == nil && !kidsModePolicy.enabled && smartAvailability?.enabled == true }

    private var libraryScopes: [CatalogSearchLibrary] {
        guard kidsModePolicy.allows(.libraries), let server = catalog.server else { return [] }
        return CatalogSearchLibrary.options(libraries: catalog.libraries, session: server.session)
    }

    private var scopedLibrary: CatalogSearchLibrary? { libraryScopes.first { $0.id == selectedLibraryID } }

    private var canSearchOtherServers: Bool { !kidsModePolicy.enabled && accounts.federatedSearchSources.count > 1 }
    private var searchQuery: SearchQuery {
        let library = scopedLibrary
        let sources = library == nil && canSearchOtherServers && searchOtherOpenServers ? accounts.federatedSearchSources : []
        return SearchQuery(term: term, sources: sources, library: library,
                           channelSearchAllowed: library == nil && kidsModePolicy.allows(.liveTV))
    }

    private struct SearchQuery: Equatable, Sendable {
        let term: String
        let sources: [ServerSession]
        let library: CatalogSearchLibrary?
        let channelSearchAllowed: Bool
    }

    private struct SmartQuery: Equatable {
        let term: String
        let allowed: Bool
    }

    var body: some View {
        let supplemented = answeredTerm == term && smartAllowed ? smartResults : nil
        let relevant = kidsModePolicy.visibleItems(supplemented?.items ?? [])
        let relevantIDs = Set(relevant.map(\.id))
        let current = loadedQuery == searchQuery ? responses : [:]
        let groups = NativeSearchSections.groups(
            titles: visible(current[.titles]?.matches ?? [], excluding: relevantIDs),
            people: visible(current[.people]?.matches ?? [], excluding: relevantIDs),
            channels: searchQuery.channelSearchAllowed ? visible(current[.channels]?.matches ?? [], excluding: relevantIDs) : []
        )
        let selectedGroups = groups.filter { selectedCategory == nil || selectedCategory == $0.category }
        let loading = loadedQuery != searchQuery || !pending.isEmpty
        let unavailable = (current[.titles]?.failedServerCount ?? 0) > 0
        let seerrResults = seerrStatus?.authenticated == true && !kidsModePolicy.enabled ? supplemented?.seerr ?? [] : []
        Group {
            if term.isEmpty {
                if history.isEmpty {
                    ContentUnavailableView("Search Your Libraries", systemImage: "magnifyingglass", description: Text("Find movies, shows, artists, and more."))
                } else {
                    recentSearches
                }
            } else if relevant.isEmpty && groups.isEmpty && seerrResults.isEmpty && loading {
                ProgressView("Searching")
            } else if relevant.isEmpty && groups.isEmpty && seerrResults.isEmpty,
                      loadedQuery == searchQuery, let error {
                ContentUnavailableView("Search Unavailable", systemImage: "wifi.exclamationmark", description: Text(error))
            } else if relevant.isEmpty && groups.isEmpty && seerrResults.isEmpty {
                VStack {
                    if unavailable { unavailableServers }
                    ContentUnavailableView.search(text: term)
                        .accessibilityIdentifier("catalog.search.empty")
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if !relevant.isEmpty { grid(relevant, title: "Smart Search") }
                        if unavailable { unavailableServers }
                        if !groups.isEmpty {
                            Picker("Result Category", selection: $selectedCategory) {
                                Text("All Results").tag(nil as NativeSearchSections.Category?)
                                ForEach(groups) { group in
                                    Text(group.category.rawValue).tag(Optional(group.category))
                                }
                            }
                            #if os(iOS)
                            .pickerStyle(.menu)
                            #endif
                            .accessibilityValue(selectedCategory?.rawValue ?? "All Results")
                            .accessibilityIdentifier("catalog.search.category")
                        }
                        ForEach(selectedGroups) { group in
                            resultGroup(group)
                        }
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
        .safeAreaInset(edge: .top, spacing: 0) {
            if !libraryScopes.isEmpty { libraryScopeMenu }
        }
        .toolbar {
            if canSearchOtherServers && scopedLibrary == nil {
                ToolbarItem {
                    Menu("Search Scope", systemImage: "server.rack") {
                        Picker("Search Scope", selection: $searchOtherOpenServers) {
                            Text("Current Server").tag(false)
                            Text("All Open Servers").tag(true)
                        }
                    }
                    .accessibilityIdentifier("catalog.search.scope")
                }
            }
        }
        .modifier(FederatedTitleGate(accounts: accounts, tab: .search, selection: $foreignSelection))
        .onChange(of: remoteInput?.updateID, initial: true) { _, _ in
            if let remoteInput { query = remoteInput.text }
        }
        .onChange(of: searchQuery) { selectedCategory = nil }
        .task {
            if kidsModePolicy.allows(.libraries) { await catalog.loadLibraries() }
        }
        .task(id: searchQuery) { await search(searchQuery) }
        .task(id: kidsModePolicy.enabled) { await checkSmartSearch() }
        .task(id: SmartQuery(term: term, allowed: smartAllowed)) { await smartSearch(term) }
        .onSubmit(of: .search) { remember(term) }
    }

    private var libraryScopeMenu: some View {
        HStack {
            Menu {
                Picker("Search Library", selection: $selectedLibraryID) {
                    Text("All Libraries").tag(nil as String?)
                    ForEach(libraryScopes) { library in
                        Text(library.title).tag(Optional(library.id))
                    }
                }
            } label: {
                Label {
                    if let scopedLibrary { Text(scopedLibrary.title) } else { Text("All Libraries") }
                } icon: {
                    Image(systemName: "books.vertical")
                }
            }
            .accessibilityIdentifier("catalog.search.library-scope")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, CatalogLayout.inset)
        .padding(.vertical, 8)
        #if os(iOS)
        .background(.bar)
        #else
        .background(.regularMaterial)
        #endif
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

    private var unavailableServers: some View {
        Label("Some servers couldn’t be searched.", systemImage: "wifi.exclamationmark")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private func visible(_ matches: [NativeSearchSections.Match], excluding smartIDs: Set<String>) -> [NativeSearchSections.Match] {
        matches.filter { match in
            guard kidsModePolicy.allows(match.item) else { return false }
            if let session = match.session, session != catalog.server?.session {
                return searchQuery.sources.contains(session)
            }
            return !smartIDs.contains(match.item.id)
        }
    }

    private func resultGroup(_ group: NativeSearchSections.Group) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(group.category.rawValue).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: CatalogLayout.gridMinimum), spacing: CatalogLayout.spacing, alignment: .top)], spacing: 22) {
                ForEach(group.matches) { match in
                    let foreignSession = match.session.flatMap { $0.accountID == accountID ? nil : $0 }
                    VStack(alignment: .leading, spacing: 4) {
                        MediaTile(catalog: foreignSession.map(CatalogModel.init(session:)) ?? catalog, item: match.item) { item in
                            remember(term)
                            if let foreignSession {
                                foreignSelection = FederatedSearch.Hit(session: foreignSession, item: item)
                            } else {
                                open(item)
                            }
                        }
                        .accessibilityHint(match.session?.serverName ?? match.item.metadata)
                        if !searchQuery.sources.isEmpty, let session = match.session {
                            Text(session.serverName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .accessibilityHidden(true)
                        }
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

    private func search(_ request: SearchQuery) async {
        guard !Task.isCancelled, request == searchQuery else { return }
        error = nil
        responses = [:]
        loadedQuery = request
        pending = [.titles]
        let sources = request.sources.isEmpty ? catalog.server.map { [$0.session] } ?? [] : request.sources
        let channelSources = request.channelSearchAllowed ? sources.filter { $0.kind != .plex } : []
        let lineups = channelLineups
        await lineups.retain(channelSources)
        guard !Task.isCancelled, request == searchQuery else { return }
        guard !request.term.isEmpty else {
            pending = []
            return
        }
        let canSearchExtras = request.library == nil && !request.term.lowercased().hasPrefix("studio:")
        var phases: [NativeSearchSections.Phase] = [.titles]
        if canSearchExtras, !sources.isEmpty { phases.append(.people) }
        if canSearchExtras, !channelSources.isEmpty { phases.append(.channels) }
        pending = Set(phases)

        let localCatalog = catalog
        if !catalog.isDemo {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }

        await NativeSearchSections().run(phases: phases) { phase in
            if let library = request.library, let source = sources.first {
                let items = try await library.search(request.term, on: MediaServer(session: source))
                return .init(matches: items.map { .init(item: $0, session: source) })
            }
            if sources.isEmpty {
                let items = try await localCatalog.search(request.term)
                return .init(matches: items.map { .init(item: $0, session: nil) })
            }
            if phase == .titles, request.sources.isEmpty, let source = sources.first {
                let items = try await MediaServer(session: source).page(.search(request.term)).items
                return .init(matches: items.map { .init(item: $0, session: source) })
            }
            let response = switch phase {
            case .titles:
                try await FederatedSearch().search(request.term, sources: sources)
            case .people:
                try await FederatedSearch { source, term in
                    try await MediaServer(session: source).page(.peopleSearch(term)).items
                }.search(request.term, sources: sources)
            case .channels:
                try await FederatedSearch { source, term in
                    let items = try await lineups.channels(for: source)
                    let matches = items.map { NativeSearchSections.Match(item: $0, session: source) }
                    return NativeSearchSections.channelMatches(term, in: matches).map(\.item)
                }.search(request.term, sources: channelSources)
            }
            return .init(matches: response.hits.map { .init(item: $0.item, session: $0.session) },
                         failedServerCount: response.failedServerCount)
        } publish: { phase, result in
            guard !Task.isCancelled, request == searchQuery else { return }
            pending.remove(phase)
            switch result {
            case .success(let response):
                responses[phase] = response
            case .failure(let failure):
                if phase == .titles { error = failure.localizedDescription }
            }
        }
    }
}
