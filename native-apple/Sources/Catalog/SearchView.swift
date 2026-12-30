import SwiftUI

struct SearchView: View {
    let catalog: CatalogModel
    let accounts: Accounts
    let open: (MediaItem) -> Void
    var remoteInput: RemoteSearchInput? = nil
    var requestsFirstScope: SeerrAccountScope? = nil
    var playMovieFromSearch: (@MainActor (NativeMediaBarActivation.Intent) async -> Bool)? = nil
    var playTVTitleFromSearch: (@MainActor (NativeMediaBarActivation.Intent) async -> Bool)? = nil
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage("resumePlayback") private var resumePlayback = true
    @State private var contextPlaybackTask: Task<Void, Never>?
    @State private var titleActionTask: Task<Void, Never>?
    @State private var titleActionFailure: (title: LocalizedStringKey, message: String)?
    @State private var searchPlaylist: SearchPlaylistSelection?
    @AppStorage(HomeVisibility.storageKey) private var hiddenHomeTitles = Data()
    @Environment(\.catalogIsAtRoot) private var atCatalogRoot
    @AppStorage("mergeOpenServerLibraries") private var mergeOpenServerLibraries = false
    @State private var searchCopies: SearchCopies?
    @State private var chosenSearchCopy: (selection: SearchCopies, match: NativeSearchSections.Match)?
    #if os(iOS)
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @State private var voiceSearch = NativeVoiceSearch.make()
    #endif
    #if os(tvOS)
    @Environment(\.catalogOpenFullDetails) private var openFullDetails
    @Environment(\.quickLookRouter) private var quickLookRouter
    @Environment(\.tvPlaybackIsPresented) private var tvPlaybackIsPresented
    @FocusState private var focusedResult: NativeSearchSections.Match.ID?
    @FocusState private var focusedCategory: ResultCategory?
    @FocusState private var focusedSearchCopy: NativeSearchSections.Match.ID?
    @Namespace private var jellyfinCategoryFocus
    @Namespace private var jellyfinCopyPickerFocus
    @State private var jellyfinReturnFocus: JellyfinReturnFocus?
    @State private var jellyfinPlaybackReturnFocus: JellyfinReturnFocus?
    @State private var searchPlaylistReturnFocus: SearchPlaylistSelection?
    @State private var searchCopiesReturnFocus: SearchCopies?
    @State private var typedSuggestions: (request: JellyfinSuggestionRequest, names: [String])?
    #endif
    @State private var query = ""
    @State private var responses: [NativeSearchSections.Phase: NativeSearchSections.Response] = [:]
    @State private var loadedQuery: SearchQuery?
    @State private var categorySelection: ResultCategory?
    @State private var selectedLibraryID: String?
    @State private var channelLineups = SearchChannelLineups()
    @State private var error: String?
    @State private var foreignSelection: FederatedSearch.TitleSelection?
    @State private var pending = Set<NativeSearchSections.Phase>()
    @State private var smartAvailability: (context: MoonbaseFeatureContext, status: NativeSmartSearch.Availability?)?
    @State private var smartAnswer: NativeSmartSearch.Answer?
    @State private var seerrAccount: (context: MoonbaseFeatureContext, status: SeerrAccountStatus?)?
    @State private var seerrResults: (query: NativeSeerrSearch.Query, titles: [SeerrTitle])?
    @State private var gameInventory = NativeGameSearchInventory()
    @State private var gameResults: (query: NativeGameSearch.Query, results: [NativeGameSearch.Result])?
    @AppStorage(NativeSearchHistory.storageKey) private var savedSearches = Data()
    @AppStorage("searchOtherOpenServers") private var searchOtherOpenServers = false

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var accountID: String { catalog.server?.session.accountID ?? "demo" }
    private var history: [String] {
        kidsModePolicy.enabled ? [] : NativeSearchHistory(data: savedSearches).recent(for: accountID)
    }
    private var smartContext: MoonbaseFeatureContext? {
        guard !kidsModePolicy.enabled, let session = catalog.server?.session, accounts.active == session else { return nil }
        return accounts.featureMoonbaseContext(for: session)
    }

    private var smartQuery: NativeSmartSearch.Query? {
        guard scopedLibrary == nil, let context = smartContext,
              smartAvailability?.context == context, smartAvailability?.status?.enabled == true else { return nil }
        return NativeSmartSearch.Query(term: term, context: context)
    }

    private var libraryScopes: [CatalogSearchLibrary] {
        guard kidsModePolicy.allows(.libraries), let server = catalog.server else { return [] }
        return CatalogSearchLibrary.options(libraries: catalog.libraries, session: server.session)
    }

    private var scopedLibrary: CatalogSearchLibrary? { libraryScopes.first { $0.id == selectedLibraryID } }

    private var seerrContext: MoonbaseFeatureContext? {
        guard kidsModePolicy.allows(.requests), let session = catalog.server?.session, accounts.active == session,
              let context = accounts.featureMoonbaseContext(for: session),
              !SeerrAccountState.shared.isSignedOut(SeerrAccountScope(session: session, companion: context.companion))
        else { return nil }
        return context
    }

    private var seerrQuery: NativeSeerrSearch.Query? {
        let context = seerrContext
        let status = seerrAccount?.context == context ? seerrAccount?.status : nil
        return NativeSeerrSearch.Query(term: term, context: context, status: status,
                                       allowsRequests: kidsModePolicy.allows(.requests), scopedToLibrary: scopedLibrary != nil)
    }

    private var gameContext: MoonbaseFeatureContext? {
        guard !kidsModePolicy.enabled, scopedLibrary == nil, let session = catalog.server?.session,
              accounts.active == session else { return nil }
        return accounts.featureMoonbaseContext(for: session)
    }

    private var gameQuery: NativeGameSearch.Query? {
        NativeGameSearch.Query(term: term, context: gameContext, active: accounts.active,
                               scopedToLibrary: scopedLibrary != nil, kidsMode: kidsModePolicy.enabled)
    }

    private var canSearchOtherServers: Bool { !kidsModePolicy.enabled && accounts.federatedSearchSources.count > 1 }

    #if os(tvOS)
    private var showsInlineJellyfinSearchScope: Bool {
        requestsFirstScope == nil && scopedLibrary == nil && canSearchOtherServers && activeJellyfinSession != nil
            && accounts.federatedSearchSources.allSatisfy { $0.kind == .jellyfin }
    }
    #endif

    private var showsSearchScopeToolbar: Bool {
        guard canSearchOtherServers, scopedLibrary == nil else { return false }
        #if os(tvOS)
        return !showsInlineJellyfinSearchScope
        #else
        return true
        #endif
    }
    private var searchQuery: SearchQuery {
        let library = scopedLibrary
        let sources = library == nil && canSearchOtherServers && searchOtherOpenServers ? accounts.federatedSearchSources : []
        #if os(iOS)
        let supportsMergedResults = UIDevice.current.userInterfaceIdiom == .phone
        #elseif os(tvOS)
        let supportsMergedResults = requestsFirstScope == nil
        #else
        let supportsMergedResults = false
        #endif
        let includesProviderIDs = supportsMergedResults && mergeOpenServerLibraries
            && sources.count > 1 && sources.allSatisfy { $0.kind == .jellyfin }
            && accounts.active == catalog.server?.session
        return SearchQuery(term: term, sources: sources, library: library, visibility: kidsModePolicy,
                           channelSearchAllowed: library == nil && kidsModePolicy.allows(.liveTV),
                           includesProviderIDs: includesProviderIDs)
    }

    private struct SearchQuery: Equatable, Sendable {
        let term: String
        let sources: [ServerSession]
        let library: CatalogSearchLibrary?
        let visibility: KidsModePolicy
        let channelSearchAllowed: Bool
        let includesProviderIDs: Bool
    }

    private struct SearchCopies: Identifiable {
        let id: NativeSearchSections.Match.ID
        let presentationID = UUID()
        let matches: [NativeSearchSections.Match]
        let request: SearchQuery
        let category: ResultCategory?
        let profileRevision: UUID
    }

    #if os(tvOS)
    private struct JellyfinSuggestionRequest: Equatable {
        let term: String
        let session: ServerSession
        let profileRevision: UUID
        let parentID: String?
        let visibility: KidsModePolicy
    }

    private var activeJellyfinSession: ServerSession? {
        guard let session = catalog.server?.session, session.kind == .jellyfin, accounts.active == session else { return nil }
        return session
    }

    private var jellyfinSuggestionRequest: JellyfinSuggestionRequest? {
        guard atCatalogRoot, let session = activeJellyfinSession, case .title(let prefix)? = CatalogSearchTerm(term) else {
            return nil
        }
        return .init(term: prefix, session: session, profileRevision: accounts.activeProfileRevision,
                     parentID: scopedLibrary?.id, visibility: kidsModePolicy)
    }

    private var keyboardSuggestions: [String] {
        if term.isEmpty, activeJellyfinSession != nil { return Array(history.prefix(MediaServer.jellyfinSuggestionLimit)) }
        guard let typedSuggestions, typedSuggestions.request == jellyfinSuggestionRequest else { return [] }
        return typedSuggestions.names
    }

    private struct JellyfinReturnFocus {
        let result: NativeSearchSections.Match.ID
        let query: SearchQuery
        let category: ResultCategory?
        let session: ServerSession
        let profileRevision: UUID
        var leftResults = false
    }
    #endif

    private var usesJellyfinCategoryRow: Bool {
        #if os(tvOS)
        atCatalogRoot && activeJellyfinSession != nil && requestsFirstScope == nil
        #else
        false
        #endif
    }

    private var contextPlaybackIsAtSearchRoot: Bool {
        #if os(tvOS)
        atCatalogRoot && !tvPlaybackIsPresented
        #else
        true
        #endif
    }

    private enum ResultCategory: Hashable {
        case all, catalog(NativeSearchSections.Category), requests, games

        var title: String {
            switch self {
            case .all: "All Results"
            case .catalog(let category): category.rawValue
            case .requests: "Requests"
            case .games: "Games"
            }
        }
    }

    var body: some View {
        searchContent
            .alert(titleActionFailure?.title ?? "Couldn’t Update the Movie", isPresented: Binding(
                get: { titleActionFailure != nil }, set: { if !$0 { titleActionFailure = nil } }
            ), presenting: titleActionFailure) { _ in
                Button("OK") { titleActionFailure = nil }
            } message: { failure in
                Text(failure.message)
            }
            .onChange(of: searchQuery) { searchPlaylist = nil }
            .onChange(of: categorySelection) { searchPlaylist = nil }
            .onChange(of: accounts.activeProfileRevision) { searchPlaylist = nil }
            .onChange(of: searchQuery) { clearSearchCopies() }
            .onChange(of: categorySelection) { clearSearchCopies() }
            .onChange(of: accounts.activeProfileRevision) { clearSearchCopies() }
            .sheet(item: $searchCopies, onDismiss: openChosenSearchCopy, content: searchCopiesPicker)
        #if os(tvOS)
            .onChange(of: contextPlaybackIsAtSearchRoot) {
                if !contextPlaybackIsAtSearchRoot {
                    searchPlaylist = nil
                    clearSearchCopies()
                }
            }
            .onChange(of: foreignSelection?.id) { previous, current in
                if previous != nil, current == nil { restoreSearchCopiesFocus() }
            }
            .sheet(item: $searchPlaylist, onDismiss: restoreSearchPlaylistFocus, content: searchPlaylistPicker)
        #else
            .sheet(item: $searchPlaylist, content: searchPlaylistPicker)
        #endif
    }

    private var searchContent: some View {
        let supplemented = smartAnswer?.result(for: smartQuery)
        let relevant = kidsModePolicy.visibleItems(supplemented?.items ?? [])
        let relevantIDs = Set(relevant.map(\.id))
        let current = loadedQuery == searchQuery ? responses : [:]
        let groups = NativeSearchSections.groups(
            titles: visible(current[.titles]?.matches ?? [], excluding: relevantIDs),
            people: visible(current[.people]?.matches ?? [], excluding: relevantIDs),
            channels: searchQuery.channelSearchAllowed ? visible(current[.channels]?.matches ?? [], excluding: relevantIDs) : [],
            foldLinkedJellyfinTitles: searchQuery.includesProviderIDs
        )
        let requests = seerrQuery
        let ordinary = requests == seerrResults?.query ? seerrResults?.titles ?? [] : []
        let gameRequest = gameQuery
        let games = gameRequest == gameResults?.query ? gameResults?.results ?? [] : []
        let categories: [ResultCategory] = [.all] + groups.map { .catalog($0.category) }
            + (ordinary.isEmpty ? [] : [.requests]) + (games.isEmpty ? [] : [.games])
        let prefersRequests = NativeSeerrSearch.prefersRequests(from: requestsFirstScope, for: requests,
                                                                hasResults: !ordinary.isEmpty)
        let selection = Binding<ResultCategory>(get: {
            let requested = categorySelection ?? (prefersRequests ? .requests : .all)
            if usesJellyfinCategoryRow && !categories.contains(requested) { return .all }
            return requested == .requests && ordinary.isEmpty ? .all : requested
        }, set: { categorySelection = $0 })
        let selectedCategory = selection.wrappedValue
        let selectedGroups = groups.filter { selectedCategory == .all || selectedCategory == .catalog($0.category) }
        #if os(tvOS)
        let returningResult = jellyfinResultToRestore(in: selectedGroups)
        #endif
        let suggested = requests == nil ? [] : NativeSeerrSearch.titles(supplemented?.seerr ?? [], excluding: Set(ordinary.map(\.id)))
        let searchingGames = gameRequest != nil && gameResults?.query != gameRequest
        let checkingSeerr = seerrContext != nil && seerrAccount?.context != seerrContext && scopedLibrary == nil
            && NativeSeerrSearch.Query.supports(term)
        let searchingSeerr = requests != nil && seerrResults?.query != requests
        let loading = loadedQuery != searchQuery || !pending.isEmpty || checkingSeerr || searchingSeerr || searchingGames
        let noResults = relevant.isEmpty && groups.isEmpty && ordinary.isEmpty && suggested.isEmpty && games.isEmpty
        let unavailable = (current[.titles]?.failedServerCount ?? 0) > 0
        return Group {
            if term.isEmpty {
                if history.isEmpty {
                    ContentUnavailableView("Search Your Libraries", systemImage: "magnifyingglass", description: Text("Find movies, shows, artists, and more."))
                } else {
                    recentSearches
                }
            } else if noResults && loading {
                ProgressView("Searching")
            } else if noResults, loadedQuery == searchQuery, let error {
                ContentUnavailableView("Search Unavailable", systemImage: "wifi.exclamationmark", description: Text(error))
            } else if noResults {
                VStack {
                    if unavailable { unavailableServers }
                    ContentUnavailableView.search(text: term)
                        .accessibilityIdentifier("catalog.search.empty")
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        #if os(tvOS)
                        if usesJellyfinCategoryRow, categories.count > 1 {
                            jellyfinCategoryRow(categories, selection: selection)
                        }
                        #endif
                        if selectedCategory == .all, !relevant.isEmpty { grid(relevant, title: "Smart Search") }
                        if unavailable { unavailableServers }
                        if !usesJellyfinCategoryRow, categories.count > 1 {
                            Picker("Result Category", selection: selection) {
                                Text("All Results").tag(ResultCategory.all)
                                ForEach(groups) { group in
                                    Text(group.category.rawValue).tag(ResultCategory.catalog(group.category))
                                }
                                if !ordinary.isEmpty { Text("Requests").tag(ResultCategory.requests) }
                                if !games.isEmpty { Text("Games").tag(ResultCategory.games) }
                            }
                            #if os(iOS)
                            .pickerStyle(.menu)
                            #endif
                            .accessibilityValue(selectedCategory.title)
                            .accessibilityIdentifier("catalog.search.category")
                        }
                        ForEach(selectedGroups) { group in
                            resultGroup(group)
                        }
                        if let requests, !ordinary.isEmpty, selectedCategory == .all || selectedCategory == .requests {
                            requestResults(ordinary, client: requests.client, heading: "Requests")
                        }
                        if let requests, !suggested.isEmpty, selectedCategory == .all {
                            requestResults(suggested, client: requests.client, heading: "Smart Search on Seerr")
                        }
                        if let gameRequest, !games.isEmpty, selectedCategory == .all || selectedCategory == .games {
                            GameSearchResultsGrid(results: games, client: gameRequest.client)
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
        .searchSuggestions {
            ForEach(keyboardSuggestions, id: \.self) { suggestion in
                Text(suggestion).searchCompletion(suggestion)
            }
        }
        .task(id: jellyfinSuggestionRequest) { await loadJellyfinSuggestions(jellyfinSuggestionRequest) }
        #else
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Movies, shows, artists")
        #endif
        .safeAreaInset(edge: .top, spacing: 0) {
            #if os(iOS)
            VStack(spacing: 0) {
                if !libraryScopes.isEmpty { libraryScopeMenu }
                voiceSearchStatus
            }
            #elseif os(tvOS)
            if showsInlineJellyfinSearchScope {
                libraryScopeMenu.focusSection()
            } else if !libraryScopes.isEmpty {
                libraryScopeMenu
            }
            #else
            if !libraryScopes.isEmpty { libraryScopeMenu }
            #endif
        }
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .topBarTrailing) { voiceSearchButton }
            #endif
            if showsSearchScopeToolbar {
                ToolbarItem { searchScopeMenu }
            }
        }
        .modifier(FederatedTitleGate(accounts: accounts, tab: .search, selection: $foreignSelection))
        .onChange(of: remoteInput?.updateID, initial: true) { _, _ in
            if let remoteInput { query = remoteInput.text }
        }
        .onChange(of: searchQuery) { previous, current in
            if requestsFirstScope == nil || previous.term != current.term { categorySelection = nil }
            #if os(tvOS)
            jellyfinReturnFocus = nil
            jellyfinPlaybackReturnFocus = nil
            #endif
        }
        #if os(tvOS)
        .onDisappear { jellyfinReturnFocus?.leftResults = true }
        .task(id: returningResult) {
            guard let returningResult else { return }
            await Task.yield()
            guard !Task.isCancelled, jellyfinResultToRestore(in: selectedGroups) == returningResult else { return }
            focusedResult = returningResult
            jellyfinReturnFocus = nil
        }
        .task(id: tvPlaybackIsPresented) {
            guard let focus = jellyfinPlaybackReturnFocus else { return }
            focusedResult = nil
            guard !tvPlaybackIsPresented else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            jellyfinPlaybackReturnFocus = nil
            focusedResult = jellyfinResultToRestore(focus, in: selectedGroups)
        }
        #endif
        .task {
            if kidsModePolicy.allows(.libraries) { await catalog.loadLibraries() }
        }
        .task(id: searchQuery) { await search(searchQuery) }
        .task(id: smartContext) { await checkSmartSearch(smartContext) }
        .task(id: smartQuery) { await smartSearch(smartQuery) }
        .task(id: seerrContext) { await checkSeerrAccount(seerrContext) }
        .task(id: seerrQuery) { await searchSeerr(seerrQuery) }
        .task(id: gameContext) {
            let identity = gameContext.map { MoonbaseGamesClient.Identity(account: $0.session, companion: $0.companion) }
            await gameInventory.retain(identity)
        }
        .task(id: gameQuery) { await searchGames(gameQuery) }
        .onSubmit(of: .search) {
            #if os(iOS)
            voiceSearch.cancel()
            #endif
            remember(term)
        }
        .onDisappear { contextPlaybackTask?.cancel() }
        .onChange(of: accounts.activeProfileRevision) { contextPlaybackTask?.cancel() }
        #if os(tvOS)
        .onChange(of: contextPlaybackIsAtSearchRoot) { titleActionTask?.cancel() }
        #endif
        .onDisappear { titleActionTask?.cancel() }
        .onChange(of: searchQuery) { titleActionTask?.cancel() }
        .onChange(of: categorySelection) { titleActionTask?.cancel() }
        .onChange(of: accounts.activeProfileRevision) { titleActionTask?.cancel() }
        #if os(iOS)
        .onDisappear { voiceSearch.cancel() }
        .onChange(of: accounts.active) { _, _ in
            if voiceSearch.phase.isRunning { query = "" }
            voiceSearch.cancel()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background || (phase != .active && voiceSearch.phase == .listening) {
                voiceSearch.cancel()
            }
        }
        #endif
    }

    #if os(iOS)
    private var voiceSearchButton: some View {
        let running = voiceSearch.phase.isRunning
        return Button {
            if running {
                voiceSearch.stop()
            } else {
                let session = accounts.active
                guard catalog.server?.session == session else { return }
                voiceSearch.start(locale: NativeVoiceSearch.recognitionLocale(locale, .autoupdatingCurrent)) { transcript in
                    guard accounts.active == session, catalog.server?.session == session else { return }
                    query = transcript
                } submit: { final in
                    guard accounts.active == session, catalog.server?.session == session else { return }
                    query = final
                    remember(final)
                }
            }
        } label: {
            if running {
                Label("Stop Voice Search", systemImage: "stop.circle")
            } else {
                Label("Voice Search", systemImage: "mic")
            }
        }
        .disabled(voiceSearch.phase == .finishing)
        .accessibilityIdentifier(running ? "catalog.search.voice.stop" : "catalog.search.voice.start")
    }

    @ViewBuilder
    private var voiceSearchStatus: some View {
        switch voiceSearch.phase {
        case .idle:
            EmptyView()
        case .preparing:
            voiceStatus(Text("Preparing Voice Search…"), systemImage: "mic")
        case .listening:
            voiceStatus(Text("Listening…"), systemImage: "waveform")
        case .finishing:
            voiceStatus(Text("Finishing Voice Search…"), systemImage: "waveform")
        case .failed(.microphoneDenied):
            voiceStatus(Text("Allow microphone access in Settings to use Voice Search."), systemImage: "mic.slash")
        case .failed(.unavailable):
            voiceStatus(Text("On-device Voice Search is unavailable for your language or device."), systemImage: "mic.slash")
        case .failed(.interrupted):
            voiceStatus(Text("Voice Search couldn’t finish. Try again."), systemImage: "mic.slash")
        case .failed(.noSpeech):
            voiceStatus(Text("No speech detected."), systemImage: "waveform.slash")
        case .failed(.noMatch):
            voiceStatus(Text("Did not catch that. Try again."), systemImage: "waveform.slash")
        }
    }

    private func voiceStatus(_ title: Text, systemImage: String) -> some View {
        Label { title } icon: { Image(systemName: systemImage) }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, CatalogLayout.inset)
            .padding(.vertical, 8)
            .background(.bar)
    }
    #endif

    private var searchScopeMenu: some View {
        Menu("Search Scope", systemImage: "server.rack") {
            Picker("Search Scope", selection: $searchOtherOpenServers) {
                Text("Current Server").tag(false)
                Text("All Open Servers").tag(true)
            }
        }
        .accessibilityIdentifier("catalog.search.scope")
    }

    private var libraryScopeMenu: some View {
        HStack {
            if !libraryScopes.isEmpty {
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
            }
            #if os(tvOS)
            if showsInlineJellyfinSearchScope { searchScopeMenu }
            #endif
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
            resultCards(group)
        }
        #if os(tvOS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        #endif
    }

    @ViewBuilder private func resultCards(_ group: NativeSearchSections.Group) -> some View {
        #if os(tvOS)
        if group.matches.count == 1, let match = group.matches.first {
            resultTile(match, copies: group.copiesByResult[match.id] ?? [])
                .containerRelativeFrame(.horizontal) { length, _ in
                    let available = max(CatalogLayout.gridMinimum, length - 2 * CatalogLayout.inset)
                    let spacing = CatalogLayout.spacing
                    let columns = max(1, Int((available + spacing) / (CatalogLayout.gridMinimum + spacing)))
                    return (available - CGFloat(columns - 1) * spacing) / CGFloat(columns)
                }
        } else {
            resultGrid(group)
        }
        #else
        resultGrid(group)
        #endif
    }

    private func resultGrid(_ group: NativeSearchSections.Group) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: CatalogLayout.gridMinimum), spacing: CatalogLayout.spacing, alignment: .top)], spacing: 22) {
            ForEach(group.matches) { match in
                resultTile(match, copies: group.copiesByResult[match.id] ?? [])
            }
        }
    }

    private func resultTile(_ match: NativeSearchSections.Match, copies: [NativeSearchSections.Match] = []) -> some View {
        let foreignSession = match.session.flatMap { $0.accountID == accountID ? nil : $0 }
        let playbackSource = copies.isEmpty ? contextPlaybackSource(for: match) : nil
        let location = copies.isEmpty ? Text(match.session?.serverName ?? match.item.metadata) : Text("\(copies.count) servers")
        return VStack(alignment: .leading, spacing: 4) {
            MediaTile(catalog: foreignSession.map(CatalogModel.init(session:)) ?? catalog, item: match.item,
                      boundsArtworkInteraction: playbackSource != nil || !copies.isEmpty) { item in
                if !copies.isEmpty {
                    presentSearchCopies(for: match, copies: copies)
                    return
                }
                remember(term)
                if let foreignSession {
                    foreignSelection = accounts.federatedTitleSelection(.init(session: foreignSession, item: item))
                } else {
                    #if os(tvOS)
                    if let session = match.session, session.kind == .jellyfin,
                       session == accounts.active, session == catalog.server?.session,
                       quickLookRouter?.style.opensQuickLook(for: item.type) != true {
                        jellyfinReturnFocus = .init(result: match.id, query: searchQuery, category: categorySelection, session: session,
                                                    profileRevision: accounts.activeProfileRevision)
                    }
                    #endif
                    open(item)
                }
            }
            #if os(tvOS)
            .focused($focusedResult, equals: match.id)
            #endif
            .accessibilityHint(location)
            .contentShape(playbackSource != nil || !copies.isEmpty ? .interaction : [], Rectangle())
            .contextMenu {
                if !copies.isEmpty {
                    Button("Select Server", systemImage: "server.rack") { presentSearchCopies(for: match, copies: copies) }
                }
                if let playbackSource { contextPlaybackAction(for: match, source: playbackSource) }
                if playbackSource == .libraryMovie, offersMovieMutations(for: match) {
                    movieMutationActions(for: match)
                }
                if playbackSource == .searchTVTitle, let seriesID = localEpisodeSeriesID(for: match) {
                    episodeActions(for: match, seriesID: seriesID)
                }
                if playbackSource == .searchTVTitle, offersSeriesActions(for: match) {
                    seriesActions(for: match)
                }
            }
            if !searchQuery.sources.isEmpty, match.session != nil {
                location
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
        }
    }

    private func presentSearchCopies(for match: NativeSearchSections.Match, copies: [NativeSearchSections.Match]) {
        let selection = SearchCopies(id: match.id, matches: copies, request: searchQuery,
                                     category: categorySelection, profileRevision: accounts.activeProfileRevision)
        guard canOpenSearchCopy(match, from: selection) else { return }
        #if os(tvOS)
        searchCopiesReturnFocus = selection
        #endif
        searchCopies = selection
    }

    private func searchCopiesPicker(_ selection: SearchCopies) -> some View {
        NavigationStack {
            List(selection.matches) { match in
                if let server = match.session?.serverName {
                    let row = SearchCopyMetadataButton(match: match, server: server, presentationID: selection.presentationID, isCurrent: {
                        searchCopies?.presentationID == selection.presentationID && canOpenSearchCopy(match, from: selection)
                    }) {
                        selectSearchCopy(match, from: selection)
                    }
                    #if os(tvOS)
                    row.focused($focusedSearchCopy, equals: match.id)
                    #else
                    row
                    #endif
                }
            }
            .navigationTitle("Select Server")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: clearSearchCopies) }
            }
            #elseif os(tvOS)
            .defaultFocus($focusedSearchCopy, selection.matches.first?.id)
            .focusScope(jellyfinCopyPickerFocus)
            .onExitCommand { searchCopies = nil }
            #endif
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }

    private func selectSearchCopy(_ match: NativeSearchSections.Match, from selection: SearchCopies) {
        guard searchCopies?.id == selection.id, canOpenSearchCopy(match, from: selection) else { return }
        chosenSearchCopy = (selection, match)
        searchCopies = nil
    }

    private func clearSearchCopies() {
        chosenSearchCopy = nil
        searchCopies = nil
        #if os(tvOS)
        searchCopiesReturnFocus = nil
        #endif
    }

    private func canOpenSearchCopy(_ match: NativeSearchSections.Match, from selection: SearchCopies) -> Bool {
        guard atCatalogRoot, contextPlaybackIsAtSearchRoot, selection.request.includesProviderIDs, selection.request == searchQuery,
              selection.request == loadedQuery, selection.category == categorySelection,
              selection.profileRevision == accounts.activeProfileRevision, accounts.active == catalog.server?.session,
              let session = match.session, selection.request.sources.contains(session),
              accounts.federatedSearchSources.contains(session), selection.matches.contains(where: { $0.id == match.id }) else {
            return false
        }
        return responses[.titles]?.matches.contains { current in
            current.id == match.id && current.session == session && current.item.type == match.item.type
        } == true
    }

    private func openChosenSearchCopy() {
        guard let chosen = chosenSearchCopy else {
            #if os(tvOS)
            restoreSearchCopiesFocus()
            #endif
            return
        }
        chosenSearchCopy = nil
        guard canOpenSearchCopy(chosen.match, from: chosen.selection), let session = chosen.match.session else { return }
        remember(term)
        if session == catalog.server?.session {
            #if os(tvOS)
            searchCopiesReturnFocus = nil
            if quickLookRouter?.style.opensQuickLook(for: chosen.match.item.type) != true {
                jellyfinReturnFocus = .init(result: chosen.selection.id, query: chosen.selection.request,
                                            category: chosen.selection.category, session: session,
                                            profileRevision: chosen.selection.profileRevision)
            }
            #endif
            open(chosen.match.item)
        } else {
            foreignSelection = accounts.federatedTitleSelection(.init(session: session, item: chosen.match.item))
        }
    }

    #if os(tvOS)
    private func restoreSearchCopiesFocus() {
        guard searchCopies == nil, foreignSelection == nil, let selection = searchCopiesReturnFocus,
              let primary = selection.matches.first, canOpenSearchCopy(primary, from: selection) else { return }
        searchCopiesReturnFocus = nil
        focusedResult = nil
        Task {
            await Task.yield()
            if searchCopies == nil, foreignSelection == nil, canOpenSearchCopy(primary, from: selection) {
                focusedResult = selection.id
            }
        }
    }
    #endif

    private func contextPlaybackSource(for match: NativeSearchSections.Match) -> NativeMediaBarActivation.Source? {
        guard contextPlaybackIsAtSearchRoot else { return nil }
        let active = accounts.active
        let session = catalog.server?.session
        if playMovieFromSearch != nil, match.offersMovieContextPlayback(active: active, catalog: session, policy: kidsModePolicy) {
            return .libraryMovie
        }
        if playTVTitleFromSearch != nil, match.offersTVTitleContextPlayback(active: active, catalog: session, policy: kidsModePolicy) {
            return .searchTVTitle
        }
        return nil
    }

    @ViewBuilder private func contextPlaybackAction(for match: NativeSearchSections.Match, source: NativeMediaBarActivation.Source) -> some View {
        let isMovie = source == .libraryMovie
        if let playTitle = isMovie ? playMovieFromSearch : playTVTitleFromSearch, let session = match.session {
            let item = catalog.resolved(match.item)
            let hasProgress = isMovie ? (item.userData?.positionTicks ?? 0) > 0 && item.userData?.played != true
                : NativeSearchSections.Match.hasTVTitlePlaybackProgress(for: item)
            let title: LocalizedStringKey = resumePlayback && hasProgress ? "Resume" : "Play"
            let revision = accounts.activeProfileRevision
            let request = searchQuery
            let category = categorySelection
            Button(title, systemImage: "play.fill") {
                guard contextPlaybackTask == nil else { return }
                let intent = NativeMediaBarActivation.Intent(item: item, accountID: session.accountID, source: source) {
                    accounts.activeProfileRevision == revision && !accounts.kidsMode.isEnabled
                        && contextPlaybackSource(for: match) == source
                        && searchQuery == request && loadedQuery == request && categorySelection == category
                        && responses[.titles]?.matches.contains(where: { $0.id == match.id }) == true
                }
                guard intent.eligible(policy: kidsModePolicy) else { return }
                #if os(tvOS)
                jellyfinPlaybackReturnFocus = .init(result: match.id, query: request, category: category,
                                                     session: session, profileRevision: revision)
                #endif
                contextPlaybackTask = Task {
                    defer { contextPlaybackTask = nil }
                    if await playTitle(intent) {
                        remember(request.term)
                    } else {
                        #if os(tvOS)
                        jellyfinPlaybackReturnFocus = nil
                        #endif
                    }
                }
            }
            .accessibilityIdentifier(isMovie ? "catalog.search.movie.play.\(item.id)" : "catalog.search.tv-title.play.\(item.id)")
        }
    }

    private enum TitleMutation {
        case watched(Bool)
        case favorite(Bool)
    }

    private var allowsLocalSearchActions: Bool {
        contextPlaybackIsAtSearchRoot && requestsFirstScope == nil && searchQuery.library == nil && searchQuery.sources.isEmpty
            && !accounts.kidsMode.isEnabled
    }

    private func offersMovieMutations(for match: NativeSearchSections.Match) -> Bool {
        allowsLocalSearchActions
            && match.offersMovieContextPlayback(active: accounts.active, catalog: catalog.server?.session, policy: kidsModePolicy)
    }

    @ViewBuilder private func movieMutationActions(for match: NativeSearchSections.Match) -> some View {
        let item = catalog.resolved(match.item)
        let watched = item.userData?.played == true
        let favorite = item.userData?.isFavorite == true
        let request = searchQuery
        let category = categorySelection
        let revision = accounts.activeProfileRevision
        Button(watched ? "Mark Unwatched" : "Mark Watched", systemImage: watched ? "eye.slash" : "eye") {
            updateMovie(.watched(!watched), match: match, request: request, category: category, revision: revision)
        }
        .accessibilityIdentifier("catalog.search.movie.watched.\(item.id)")
        .disabled(titleActionTask != nil)
        Button(favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: favorite ? "heart.fill" : "heart") {
            updateMovie(.favorite(!favorite), match: match, request: request, category: category, revision: revision)
        }
        .accessibilityIdentifier("catalog.search.movie.favorite.\(item.id)")
        .disabled(titleActionTask != nil)
        activityVisibilityActions(for: item, seriesID: nil) {
            isCurrentMovieResult(match, request: request, category: category, revision: revision)
        }
        if kidsModePolicy.allows(.editLibrary) {
            playlistAction(for: match, request: request, category: category, revision: revision)
        }
    }

    private func playlistAction(for match: NativeSearchSections.Match, request: SearchQuery,
                                category: ResultCategory?, revision: UUID) -> some View {
        Button("Add to Playlist", systemImage: "music.note.list") {
            let selection = SearchPlaylistSelection(match: match, query: request, category: category, revision: revision)
            guard searchPlaylist == nil, titleActionTask == nil, kidsModePolicy.allows(.editLibrary),
                  isCurrentPlaylistResult(selection) else { return }
            #if os(tvOS)
            searchPlaylistReturnFocus = selection
            #endif
            searchPlaylist = selection
        }
        .accessibilityIdentifier("catalog.search.\(match.item.type.lowercased()).playlist.\(match.item.id)")
        .disabled(titleActionTask != nil || searchPlaylist != nil
                  || match.item.type == "Series" && contextPlaybackTask != nil)
    }

    private struct SearchPlaylistSelection: Identifiable {
        let id = UUID()
        let match: NativeSearchSections.Match
        let query: SearchQuery
        let category: ResultCategory?
        let revision: UUID
    }

    @ViewBuilder private func searchPlaylistPicker(_ selection: SearchPlaylistSelection) -> some View {
        if let server = catalog.server, authorizesSearchPlaylist(selection) {
            #if os(iOS)
            let allowsCreation = UIDevice.current.userInterfaceIdiom == .phone
            #elseif os(tvOS)
            let allowsCreation = true
            #else
            let allowsCreation = false
            #endif
            let isSeries = selection.match.item.type == "Series"
            AddToLibraryListView(client: LibraryListsClient(server: server), kind: .playlist, item: selection.match.item,
                                 privatePlaylistIsCurrent: { authorizesSearchPlaylist(selection) },
                                 verifiesPrivatePlaylistMembership: !isSeries, allowsPrivatePlaylistCreation: allowsCreation,
                                 addsSeriesToPrivatePlaylist: isSeries)
        }
    }

    private func authorizesSearchPlaylist(_ selection: SearchPlaylistSelection) -> Bool {
        searchPlaylist?.id == selection.id && kidsModePolicy.allows(.editLibrary) && isCurrentPlaylistResult(selection)
    }

    private func isCurrentPlaylistResult(_ selection: SearchPlaylistSelection) -> Bool {
        if selection.match.item.type == "Series" {
            return isCurrentSeriesResult(selection.match, request: selection.query,
                                         category: selection.category, revision: selection.revision)
        }
        if let seriesID = selection.match.item.seriesID, selection.match.item.type == "Episode" {
            return isCurrentEpisodeResult(selection.match, seriesID: seriesID, request: selection.query,
                                          category: selection.category, revision: selection.revision)
        }
        return isCurrentMovieResult(selection.match, request: selection.query, category: selection.category, revision: selection.revision)
    }

    #if os(tvOS)
    private func restoreSearchPlaylistFocus() {
        guard let selection = searchPlaylistReturnFocus else { return }
        searchPlaylistReturnFocus = nil
        func canRestore() -> Bool {
            searchPlaylist == nil && isCurrentPlaylistResult(selection)
        }
        guard canRestore() else { return }
        focusedResult = nil
        Task {
            await Task.yield()
            if canRestore() { focusedResult = selection.match.id }
        }
    }
    #endif

    private func isCurrentMovieResult(_ match: NativeSearchSections.Match, request: SearchQuery,
                                      category: ResultCategory?, revision: UUID) -> Bool {
        accounts.activeProfileRevision == revision && offersMovieMutations(for: match)
            && searchQuery == request && loadedQuery == request && categorySelection == category
            && responses[.titles]?.matches.contains(where: { $0.id == match.id && $0.item.type == "Movie" }) == true
    }

    private func updateMovie(_ mutation: TitleMutation, match: NativeSearchSections.Match, request: SearchQuery,
                             category: ResultCategory?, revision: UUID) {
        func isCurrent() -> Bool {
            isCurrentMovieResult(match, request: request, category: category, revision: revision)
        }
        performTitleAction(errorTitle: "Couldn’t Update the Movie", isCurrent: isCurrent) {
            switch mutation {
            case .watched(let enabled):
                try await catalog.updateJellyfinMovieWatched(itemID: match.item.id, enabled: enabled, isCurrent: isCurrent)
            case .favorite(let enabled):
                try await catalog.updateJellyfinFavorite(itemID: match.item.id, type: match.item.type, enabled: enabled, isCurrent: isCurrent)
            }
        }
    }

    private func performTitleAction(errorTitle: LocalizedStringKey, isCurrent: @escaping @MainActor () -> Bool,
                                    action: @escaping @MainActor () async throws -> Void) {
        guard titleActionTask == nil, isCurrent() else { return }
        titleActionTask = Task {
            defer { titleActionTask = nil }
            do { try await action() }
            catch is CancellationError {}
            catch {
                if !Task.isCancelled, isCurrent() {
                    titleActionFailure = (errorTitle, error.localizedDescription)
                }
            }
        }
    }

    private func localEpisodeSeriesID(for match: NativeSearchSections.Match) -> String? {
        guard allowsLocalSearchActions, match.item.type == "Episode",
              match.offersTVTitleContextPlayback(active: accounts.active, catalog: catalog.server?.session, policy: kidsModePolicy),
              let seriesID = match.item.seriesID, !seriesID.isEmpty,
              seriesID.caseInsensitiveCompare(match.item.id) != .orderedSame else { return nil }
        return seriesID
    }

    private func isCurrentEpisodeResult(_ match: NativeSearchSections.Match, seriesID: String, request: SearchQuery,
                                        category: ResultCategory?, revision: UUID) -> Bool {
        contextPlaybackTask == nil && accounts.activeProfileRevision == revision
            && localEpisodeSeriesID(for: match) == seriesID
            && searchQuery == request && loadedQuery == request && categorySelection == category
            && responses[.titles]?.matches.contains(where: {
                $0.id == match.id && $0.item.type == "Episode" && $0.item.seriesID == seriesID
            }) == true
    }

    @ViewBuilder private func episodeActions(for match: NativeSearchSections.Match, seriesID: String) -> some View {
        let item = catalog.resolved(match.item)
        let watched = item.userData?.played == true
        let favorite = item.userData?.isFavorite == true
        let request = searchQuery
        let category = categorySelection
        let revision = accounts.activeProfileRevision
        let isCurrent: @MainActor () -> Bool = {
            isCurrentEpisodeResult(match, seriesID: seriesID, request: request, category: category, revision: revision)
        }

        Button(watched ? "Mark Unwatched" : "Mark Watched", systemImage: watched ? "eye.slash" : "eye") {
            performTitleAction(errorTitle: "Couldn’t Update the Episode", isCurrent: isCurrent) {
                try await catalog.updateJellyfinEpisodeWatched(itemID: item.id, seriesID: seriesID,
                                                              enabled: !watched, isCurrent: isCurrent)
            }
        }
        .accessibilityIdentifier("catalog.search.episode.watched.\(item.id)")
        .disabled(titleActionTask != nil || contextPlaybackTask != nil)
        Button(favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: favorite ? "heart.fill" : "heart") {
            performTitleAction(errorTitle: "Couldn’t Update the Episode", isCurrent: isCurrent) {
                try await catalog.updateJellyfinFavorite(itemID: item.id, type: "Episode", seriesID: seriesID,
                                                       enabled: !favorite, isCurrent: isCurrent)
            }
        }
        .accessibilityIdentifier("catalog.search.episode.favorite.\(item.id)")
        .disabled(titleActionTask != nil || contextPlaybackTask != nil)
        Button("Go to Series", systemImage: "tv") {
            performTitleAction(errorTitle: "Couldn’t Open the Series", isCurrent: isCurrent) {
                let episode = try await catalog.details(for: item)
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
                guard episode.id == item.id, episode.type == "Episode", episode.seriesID == seriesID else {
                    throw MediaServerError.invalidResponse
                }
                let series = try await catalog.details(for: MediaItem(id: seriesID, name: "", type: "Series"))
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
                guard series.type == "Series", kidsModePolicy.allows(series) else { throw MediaServerError.invalidResponse }
                #if os(tvOS)
                if let openFullDetails, let session = match.session {
                    jellyfinReturnFocus = .init(result: match.id, query: request, category: category,
                                                session: session, profileRevision: revision)
                    openFullDetails(series)
                    return
                }
                #endif
                open(series)
            }
        }
        .accessibilityIdentifier("catalog.search.episode.series.\(item.id)")
        .disabled(titleActionTask != nil || contextPlaybackTask != nil)
        activityVisibilityActions(for: item, seriesID: seriesID, matchesCurrentSearch: isCurrent)
        if kidsModePolicy.allows(.editLibrary) {
            playlistAction(for: match, request: request, category: category, revision: revision)
        }
    }

    private enum ActivityHide: String {
        case resume
        case nextUp = "next-up"
    }

    private var supportsSearchActivityVisibility: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #elseif os(tvOS)
        true
        #else
        false
        #endif
    }

    @ViewBuilder private func activityVisibilityActions(for item: MediaItem, seriesID: String?,
                                                         matchesCurrentSearch: @escaping @MainActor () -> Bool) -> some View {
        if supportsSearchActivityVisibility, atCatalogRoot,
           let server = catalog.server, server.session.kind == .jellyfin, accounts.active == server.session {
            let visibility = HomeVisibility(data: hiddenHomeTitles)
            let viewer = server.session.accountID
            if HomeVisibility.hasResumeBookmark(item), visibility.showsInContinueWatching(item, accountID: viewer) {
                activityVisibilityButton("Hide from Continue Watching", row: .resume, item: item, seriesID: seriesID,
                                         server: server, matchesCurrentSearch: matchesCurrentSearch)
            }
            if seriesID != nil, visibility.showsInNextUp(item, accountID: viewer) {
                activityVisibilityButton("Hide from Next Up", row: .nextUp, item: item, seriesID: seriesID,
                                         server: server, matchesCurrentSearch: matchesCurrentSearch)
            }
        }
    }

    private func activityVisibilityButton(_ title: LocalizedStringKey, row: ActivityHide, item: MediaItem, seriesID: String?,
                                          server: MediaServer, matchesCurrentSearch: @escaping @MainActor () -> Bool) -> some View {
        Button(title, systemImage: "eye.slash") {
            @MainActor func isCurrent() -> Bool {
                atCatalogRoot && contextPlaybackTask == nil && searchPlaylist == nil
                    && accounts.active == server.session && catalog.server?.session == server.session && matchesCurrentSearch()
            }
            performTitleAction(errorTitle: "Couldn’t Hide the Title", isCurrent: isCurrent) {
                let current = try await server.item(item.id)
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
                guard current.id == item.id, current.type == item.type, !current.isTrailer,
                      current.seriesID == seriesID else { throw MediaServerError.invalidResponse }
                if let seriesID {
                    let series = try await server.item(seriesID)
                    try Task.checkCancellation()
                    guard isCurrent() else { throw CancellationError() }
                    guard series.id == seriesID, series.type == "Series" else { throw MediaServerError.invalidResponse }
                }

                // Jellyfin cannot hide a resume row on the server while keeping the bookmark.
                let account = server.session.accountID
                var visibility = HomeVisibility(data: hiddenHomeTitles)
                switch row {
                case .resume:
                    guard HomeVisibility.hasResumeBookmark(current) else { return }
                    visibility.hide(current, accountID: account)
                case .nextUp:
                    visibility.hideFromNextUp(current, accountID: account)
                }
                hiddenHomeTitles = visibility.data
            }
        }
        .disabled(titleActionTask != nil || contextPlaybackTask != nil)
        .accessibilityIdentifier("catalog.search.hide-\(row.rawValue).\(item.id)")
    }

    private func offersSeriesActions(for match: NativeSearchSections.Match) -> Bool {
        allowsLocalSearchActions && match.item.type == "Series"
            && match.offersTVTitleContextPlayback(active: accounts.active, catalog: catalog.server?.session, policy: kidsModePolicy)
    }

    private func isCurrentSeriesResult(_ match: NativeSearchSections.Match, request: SearchQuery,
                                       category: ResultCategory?, revision: UUID) -> Bool {
        contextPlaybackTask == nil && accounts.activeProfileRevision == revision && offersSeriesActions(for: match)
            && searchQuery == request && loadedQuery == request && categorySelection == category
            && responses[.titles]?.matches.contains(where: { $0.id == match.id && $0.item.type == "Series" }) == true
    }

    @ViewBuilder private func seriesActions(for match: NativeSearchSections.Match) -> some View {
        let item = catalog.resolved(match.item)
        let favorite = item.userData?.isFavorite == true
        let request = searchQuery
        let category = categorySelection
        let revision = accounts.activeProfileRevision
        let isCurrent: @MainActor () -> Bool = {
            isCurrentSeriesResult(match, request: request, category: category, revision: revision)
        }

        if kidsModePolicy.allows(.markWatched), let watched = item.userData?.played,
           let total = item.recursiveItemCount, total > 0,
           let unwatched = item.userData?.unplayedItemCount, (0...total).contains(unwatched) {
            Button(watched ? "Mark Unwatched" : "Mark Watched", systemImage: watched ? "eye.slash" : "eye") {
                performTitleAction(errorTitle: "Couldn’t Update the Series", isCurrent: isCurrent) {
                    try await catalog.updateJellyfinSeriesWatched(itemID: item.id, enabled: !watched, isCurrent: isCurrent)
                }
            }
            .accessibilityIdentifier("catalog.search.series.watched.\(item.id)")
            .disabled(titleActionTask != nil || contextPlaybackTask != nil)
        }
        Button(favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: favorite ? "heart.fill" : "heart") {
            performTitleAction(errorTitle: "Couldn’t Update the Series", isCurrent: isCurrent) {
                try await catalog.updateJellyfinFavorite(itemID: item.id, type: "Series", enabled: !favorite, isCurrent: isCurrent)
            }
        }
        .accessibilityIdentifier("catalog.search.series.favorite.\(item.id)")
        .disabled(titleActionTask != nil || contextPlaybackTask != nil)
        if kidsModePolicy.allows(.editLibrary) {
            playlistAction(for: match, request: request, category: category, revision: revision)
        }
    }

    #if os(tvOS)
    private func jellyfinCategoryRow(_ categories: [ResultCategory], selection: Binding<ResultCategory>) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 18) {
                ForEach(categories, id: \.self) { category in
                    let isSelected = selection.wrappedValue == category
                    Button {
                        selection.wrappedValue = category
                    } label: {
                        HStack(spacing: 10) {
                            Text(LocalizedStringKey(category.title))
                            Image(systemName: "checkmark")
                                .opacity(isSelected ? 1 : 0)
                                .accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(.bordered)
                    .focused($focusedCategory, equals: category)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("catalog.search.category." + category.title)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 8)
        }
        .scrollIndicators(.hidden)
        .defaultFocus($focusedCategory, selection.wrappedValue, priority: .userInitiated)
        .focusScope(jellyfinCategoryFocus)
        .focusSection()
        .onChange(of: focusedCategory) { previous, next in
            guard previous != nil, let next, categories.contains(next) else { return }
            selection.wrappedValue = next
        }
    }

    private func loadJellyfinSuggestions(_ request: JellyfinSuggestionRequest?) async {
        guard !Task.isCancelled, request == jellyfinSuggestionRequest else { return }
        typedSuggestions = nil
        guard let request else { return }
        do {
            try await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, request == jellyfinSuggestionRequest else { return }
            let page = try await MediaServer(session: request.session)
                .page(.jellyfinSearchSuggestions(request.term, parentID: request.parentID))
            guard !Task.isCancelled, request == jellyfinSuggestionRequest else { return }
            var seen = Set([request.term.lowercased()])
            let names = page.items.filter { MediaServer.jellyfinSuggestionTypes.contains($0.type) && request.visibility.allows($0) }
                .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            typedSuggestions = (request, Array(names.prefix(MediaServer.jellyfinSuggestionLimit)))
        } catch {
            // Catalog results load independently of keyboard suggestions.
        }
    }

    private func jellyfinResultToRestore(in groups: [NativeSearchSections.Group]) -> NativeSearchSections.Match.ID? {
        guard let focus = jellyfinReturnFocus, focus.leftResults else { return nil }
        return jellyfinResultToRestore(focus, in: groups)
    }

    private func jellyfinResultToRestore(_ focus: JellyfinReturnFocus, in groups: [NativeSearchSections.Group]) -> NativeSearchSections.Match.ID? {
        guard atCatalogRoot, focus.query == searchQuery, focus.category == categorySelection,
              focus.session == accounts.active, focus.session == catalog.server?.session,
              focus.profileRevision == accounts.activeProfileRevision,
              groups.contains(where: { $0.matches.contains(where: { $0.id == focus.result }) }) else { return nil }
        return focus.result
    }
    #endif

    private func requestResults(_ titles: [SeerrTitle], client: SeerrClient, heading: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(heading).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ForEach(titles) { title in
                NavigationLink {
                    SeerrTitleView(client: client, initial: title)
                } label: {
                    SeerrTitleRow(item: title)
                }
                .accessibilityIdentifier("catalog.search.seerr.\(title.id)")
            }
        }
    }

    private func remember(_ term: String) {
        guard !kidsModePolicy.enabled else { return }
        var saved = NativeSearchHistory(data: savedSearches)
        saved.add(term, accountID: accountID)
        savedSearches = saved.data
    }

    private func checkSmartSearch(_ context: MoonbaseFeatureContext?) async {
        guard !Task.isCancelled, context == smartContext else { return }
        guard let context else { smartAvailability = nil; return }
        let client = NativeSmartSearch(server: MediaServer(session: context.session), companion: context.companion)
        let status = await client.availability()
        guard !Task.isCancelled, context == smartContext else { return }
        smartAvailability = (context, status)
    }

    private func checkSeerrAccount(_ context: MoonbaseFeatureContext?) async {
        guard !Task.isCancelled, context == seerrContext else { return }
        guard let context else { seerrAccount = nil; return }
        let client = SeerrClient(server: MediaServer(session: context.session), companion: context.companion)
        let status = try? await client.establishAccount()
        guard !Task.isCancelled, context == seerrContext else { return }
        seerrAccount = (context, status)
    }

    private func searchSeerr(_ request: NativeSeerrSearch.Query?) async {
        guard !Task.isCancelled, request == seerrQuery else { return }
        guard let request else { seerrResults = nil; return }
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        let page = try? await request.client.send(.search(request.term, page: 1), as: SeerrPage.self)
        guard !Task.isCancelled, request == seerrQuery else { return }
        seerrResults = (request, NativeSeerrSearch.titles(page?.media ?? []))
    }

    private func searchGames(_ request: NativeGameSearch.Query?) async {
        guard !Task.isCancelled, request == gameQuery else { return }
        guard let request else { gameResults = nil; return }
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        let games = (try? await gameInventory.matches(request)) ?? []
        guard !Task.isCancelled, request == gameQuery else { return }
        gameResults = (request, games)
    }

    private func smartSearch(_ request: NativeSmartSearch.Query?) async {
        guard !Task.isCancelled, request == smartQuery else { return }
        guard let request else { smartAnswer = nil; return }
        do {
            try await Task.sleep(for: .milliseconds(400))
            let value = try await request.client.search(request.term)
            guard !Task.isCancelled, request == smartQuery else { return }
            smartAnswer = NativeSmartSearch.Answer(query: request, value: value)
        } catch {
            guard !Task.isCancelled, request == smartQuery else { return }
            smartAnswer = nil
        }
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
        guard let term = CatalogSearchTerm(request.term) else {
            pending = []
            return
        }
        let canSearchExtras = request.library == nil && term.isTitleSearch
        var phases: [NativeSearchSections.Phase] = [.titles]
        if canSearchExtras, !sources.isEmpty { phases.append(.people) }
        if canSearchExtras, !channelSources.isEmpty { phases.append(.channels) }
        pending = Set(phases)

        let localCatalog = catalog
        let seriesProgressSession = playTVTitleFromSearch == nil ? nil : catalog.server?.session
        if !catalog.isDemo {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }

        let loadTitles: FederatedSearch.Loader = { source, term in
            try await MediaServer(session: source).searchTitles(term, includingSeriesProgress: source == seriesProgressSession,
                                                                includingProviderIDs: request.includesProviderIDs) {
                request.visibility.allows($0)
            }
        }
        await NativeSearchSections().run(phases: phases) { phase in
            if let library = request.library, let source = sources.first {
                let items = try await library.search(request.term, on: MediaServer(session: source),
                                                     includingSeriesProgress: source == seriesProgressSession)
                return .init(matches: items.map { .init(item: $0, session: source) })
            }
            if sources.isEmpty {
                let items = try await localCatalog.search(request.term)
                return .init(matches: items.map { .init(item: $0, session: nil) })
            }
            if phase == .titles, request.sources.isEmpty, let source = sources.first {
                let items = try await loadTitles(source, request.term)
                return .init(matches: items.map { .init(item: $0, session: source) })
            }
            let response = switch phase {
            case .titles:
                try await FederatedSearch(load: loadTitles).search(request.term, sources: sources)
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

private struct SearchCopyMetadataButton: View {
    let match: NativeSearchSections.Match
    let server: String
    let presentationID: UUID
    let isCurrent: @MainActor () -> Bool
    let open: () -> Void
    @State private var state = LoadState.loading

    private enum LoadState: Equatable {
        case loading
        case available(JellyfinSearchCopySummary)
        case unavailable

        var media: String {
            guard case .available(let summary) = self else { return "" }
            return [summary.video, summary.audio, summary.size.map {
                ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
            }].compactMap { $0 }.joined(separator: " · ")
        }

        var status: String? {
            switch self {
            case .loading: return nil
            case .unavailable: return String(localized: "Unavailable")
            case .available(let summary):
                switch summary.activity {
                case .watched: return String(localized: "Watched")
                case .progress(let wholePercent):
                    let percentage = (Double(wholePercent) / 100).formatted(.percent.precision(.fractionLength(0)))
                    return "\(percentage) \(String(localized: "Completed"))"
                case nil: return nil
                }
            }
        }
    }

    var body: some View {
        Button {
            if isCurrent() { open() }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Open on \(server)")
                Text(match.item.name).font(.subheadline).foregroundStyle(.secondary)
                #if os(tvOS)
                // Reserve the facts line so a late response cannot move the selected row.
                Text([state.media, state.status ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(height: 36)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .leading) {
                        if state == .loading { ProgressView().controlSize(.small) }
                    }
                    .accessibilityHidden(true)
                #else
                if state == .loading {
                    ProgressView().controlSize(.small)
                }
                if !state.media.isEmpty {
                    Text(state.media).font(.caption).foregroundStyle(.secondary)
                }
                if let status = state.status {
                    Text(status).font(.caption.weight(.semibold))
                }
                #endif
            }
        }
        .accessibilityLabel(Text("Open on \(server)"))
        .accessibilityHint(Text(match.item.name))
        .accessibilityValue(Text([state.media, state.status ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")))
        .task(id: presentationID) {
            guard isCurrent() else { return }
            state = .loading
            let summary = try? await JellyfinSearchCopySummary.load(for: match)
            guard !Task.isCancelled, isCurrent() else { return }
            state = summary.map(LoadState.available) ?? .unavailable
        }
    }
}
