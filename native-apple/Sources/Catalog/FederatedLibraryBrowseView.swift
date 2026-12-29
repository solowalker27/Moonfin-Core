import SwiftUI

struct FederatedLibraryBrowseView: View {
    let group: FederatedLibrary.Group
    let catalog: CatalogModel
    let accounts: Accounts
    let open: (MediaItem) -> Void

    @Environment(\.kidsModePolicy) private var kidsModePolicy
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var selectedCategory: String?
    #else
    @FocusState private var focusedCard: CardOccurrence?
    @State private var deferredTVJump: JumpRequest?
    #endif
    @AppStorage(LibraryBrowsingPreferences.storageKey) private var browsingData = Data()
    @State private var pager: FederatedLibrary.Pager?
    @State private var loadedOptions: LoadOptions?
    @State private var snapshot: FederatedLibrary.Snapshot?
    @State private var loading = false
    @State private var pageRequest = 0
    @State private var retryRequest = 0
    @State private var search = ""
    @State private var foreignSelection: FederatedSearch.TitleSelection?
    @State private var facetOptions = LibraryBrowseFacetOptions()
    @State private var showsAlphabetPicker = false
    @State private var pendingJump: JumpRequest?
    @State private var completedJumpID: UUID?
    @State private var completedQuery: Query?
    @State private var scrollTarget: ScrollTarget?

    struct LoadOptions: Equatable {
        let group: FederatedLibrary.Group
        let filters: LibraryBrowseFilters
        let sort: LibrarySort
        let retryRequest: Int
    }

    struct Query: Equatable {
        let allowed: Bool
        let options: LoadOptions
        let search: String
        let pageRequest: Int
    }

    private struct JumpRequest: Equatable {
        let id = UUID()
        let letter: String
        let query: Query
    }

    private struct LoadRequest: Equatable {
        let query: Query
        let jump: JumpRequest?
        let fillsGroups: Bool
    }

    private struct ScrollTarget: Equatable {
        let jump: JumpRequest
        let cardID: FederatedLibrary.Card.ID
    }

    #if os(tvOS)
    private struct CardOccurrence: Hashable {
        let cardID: FederatedLibrary.Card.ID
        let category: String?
    }
    #endif

    private var scope: LibraryBrowsingPreferences.Scope {
        .init(accountID: catalog.server?.session.accountID ?? "", libraryID: "moonfin-merged-\(group.kind.rawValue)", genreID: nil)
    }

    private var options: LibraryBrowsingPreferences.Options {
        LibraryBrowsingPreferences(data: browsingData).options(scope: scope, initialFilter: .all)
    }

    private var isAuthorized: Bool {
        let sources = accounts.federatedSearchSources
        return !kidsModePolicy.enabled && group.members.allSatisfy { sources.contains($0.session) }
    }

    private var facetSources: [LibraryBrowseFacets.Source] {
        guard isAuthorized else { return [] }
        return group.members.map { .init(session: $0.session, parentID: $0.libraryID, itemTypes: group.kind.itemType) }
    }

    private var canGroupLibrary: Bool {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        #endif
        return isAuthorized && accounts.active == catalog.server?.session && group.isJellyfinGroup
    }

    private var activeGrouping: LibraryBrowsingPreferences.Grouping { canGroupLibrary ? options.grouping : .none }
    private var showsGroupedResults: Bool { activeGrouping != .none }

    private var effectiveSort: LibrarySort {
        options.sort.limitingCriticRating(to: group.supportsCriticRating).limitingActivity(to: nil)
            .limitingRandom(to: false)
    }

    private var query: Query {
        let filters = group.supportedBrowseFilters(options.filters)
        return Query(allowed: isAuthorized,
                     options: LoadOptions(group: group, filters: filters, sort: effectiveSort, retryRequest: retryRequest),
                     search: search.trimmingCharacters(in: .whitespacesAndNewlines), pageRequest: pageRequest)
    }

    private var alphabetApplies: Bool { LibraryAlphabet.applies(sort: effectiveSort, genreScope: nil) }
    private var showsAlphabet: Bool { !showsGroupedResults && alphabetApplies && options.showsAlphabet }
    private var canJump: Bool {
        isAuthorized && showsAlphabet && loadedOptions == query.options &&
        (!visibleCards.isEmpty || snapshot?.hasMore == true)
    }

    private var loadRequest: LoadRequest {
        let current = query
        let jump = showsAlphabet && pendingJump?.query == current ? pendingJump : nil
        return LoadRequest(query: current, jump: jump, fillsGroups: showsGroupedResults)
    }

    private var visibleCards: [FederatedLibrary.Card] {
        let current = query
        guard current.allowed, loadedOptions == current.options else { return [] }
        return snapshot?.cards.filter { $0.matches(current.search) } ?? []
    }

    var body: some View {
        Group {
            if !isAuthorized {
                ContentUnavailableView("Open Servers Have Changed", systemImage: "server.rack",
                                       description: Text("Return to Libraries to see the servers you can browse."))
            } else {
                #if os(iOS)
                catalogReader
                    .searchable(text: $search, prompt: "Filter \(group.kind.title)")
                    .toolbar { browseActions }
                    .refreshable { retryRequest += 1 }
                #else
                Group {
                    if canGroupLibrary {
                        catalogReader
                    } else {
                        catalogReader.searchable(text: $search, prompt: "Filter \(group.kind.title)")
                    }
                }
                .sheet(isPresented: $showsAlphabetPicker, onDismiss: {
                    guard let selection = deferredTVJump else { return }
                    deferredTVJump = nil
                    if selection.query == query { jump(selection.letter) }
                }) { alphabetPicker }
                #endif
            }
        }
        .navigationTitle(group.kind.title)
        .modifier(FederatedTitleGate(accounts: accounts, tab: .libraries, selection: $foreignSelection))
        .onChange(of: query) { _, current in
            if pendingJump?.query != current { resetAlphabetJump() }
        }
        .onChange(of: showsAlphabet) { _, enabled in
            if !enabled { resetAlphabetJump() }
        }
        .onDisappear { resetAlphabetJump() }
        .task(id: loadRequest) { await fetch(loadRequest) }
        .task(id: facetSources) { await facetOptions.load(sources: facetSources) }
    }

    private var catalogReader: some View {
        ScrollViewReader { proxy in
            catalogScroll
                #if os(iOS)
                .onChange(of: selectedCategory) { _, _ in
                    if showsGroupedResults { proxy.scrollTo("catalog.merged.grouped-top", anchor: .top) }
                }
                .onChange(of: accounts.activeProfileRevision) { _, _ in selectedCategory = nil }
                #endif
                .onChange(of: activeGrouping) { _, _ in
                    #if os(iOS)
                    selectedCategory = nil
                    #endif
                    if showsGroupedResults { proxy.scrollTo("catalog.merged.grouped-top", anchor: .top) }
                }
                .task(id: scrollTarget) {
                    guard let target = scrollTarget else { return }
                    await Task.yield()
                    guard !Task.isCancelled, target == scrollTarget, target.jump == loadRequest.jump else { return }
                    proxy.scrollTo(target.cardID, anchor: .top)
                    #if os(tvOS)
                    await Task.yield()
                    if !Task.isCancelled, target == scrollTarget, target.jump == loadRequest.jump {
                        focusedCard = CardOccurrence(cardID: target.cardID, category: nil)
                    }
                    #endif
                }
        }
    }

    private var catalogScroll: some View {
        let cards = visibleCards
        let currentSnapshot = loadedOptions == query.options ? snapshot : nil
        let groups = LibraryTitleGroup.sections(for: cards, grouping: activeGrouping) { $0.primary.item }
        #if os(iOS)
        let selected = groups.first { $0.id == selectedCategory } ?? groups.first
        #endif
        return ScrollView {
            if showsGroupedResults {
                Color.clear.frame(height: 0).accessibilityHidden(true).id("catalog.merged.grouped-top")
            }
            if let currentSnapshot, currentSnapshot.failedServerCount > 0, !currentSnapshot.allSourcesUnavailable {
                Label("Some servers couldn’t be browsed.", systemImage: "wifi.exclamationmark")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !cards.isEmpty {
                #if os(tvOS)
                if showsGroupedResults {
                    groupedResults(groups)
                } else {
                    results(cards, category: nil)
                }
                #else
                results(selected?.items ?? cards, category: selected?.id)
                #endif
            } else if loading {
                ProgressView("Loading Titles")
            } else if currentSnapshot?.allSourcesUnavailable == true {
                ContentUnavailableView {
                    Label("Library Unavailable", systemImage: "wifi.exclamationmark")
                } actions: {
                    Button("Try Again") { retryRequest += 1 }
                }
            } else if currentSnapshot != nil {
                if query.search.isEmpty {
                    ContentUnavailableView("No Titles", systemImage: group.kind.icon)
                } else {
                    ContentUnavailableView.search(text: query.search)
                }
            }
            if !cards.isEmpty && loading {
                ProgressView()
            } else if currentSnapshot?.hasMore == true && query.search.isEmpty && !showsGroupedResults {
                Button("Load More") { pageRequest += 1 }
                    .padding()
            }
        }
        .contentMargins(.horizontal, CatalogLayout.inset, for: .scrollContent)
        .contentMargins(.bottom, CatalogLayout.inset, for: .scrollContent)
        #if os(tvOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: CatalogLayout.spacing) {
                browseActions
                if canGroupLibrary {
                    TextField("Search", text: $search)
                        .frame(maxWidth: 460)
                        .accessibilityIdentifier("catalog.merged.search")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, CatalogLayout.inset)
            .padding(.vertical, 8)
            .focusSection()
        }
        #else
        .safeAreaInset(edge: .top, spacing: 0) {
            if let selected {
                LibraryGroupedCategoryMenu(current: selected, groups: groups, selection: $selectedCategory)
            }
        }
        .safeAreaInset(edge: .trailing, spacing: 0) {
            if canJump, horizontalSizeClass == .compact, !dynamicTypeSize.isAccessibilitySize, !voiceOverEnabled {
                LibraryAlphabetRail(jump: jump)
                    .padding(.trailing, 4)
            }
        }
        #endif
    }

    #if os(tvOS)
    private func groupedResults(_ sections: [LibraryTitleGroup<FederatedLibrary.Card>]) -> some View {
        LazyVStack(alignment: .leading, spacing: CatalogLayout.spacing) {
            ForEach(sections) { section in
                let identifier = "catalog.merged.\(section.id)"
                VStack(alignment: .leading, spacing: 8) {
                    Text(section.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(identifier)
                        .padding(.horizontal, CatalogLayout.inset)
                    NativeHomeMediaRow(items: section.items, style: .classic, prefersWide: false,
                                       identifier: identifier, media: \.primary.item) { card, _, _ in
                        posterCard(card, category: section.id)
                    }
                }
                .focusSection()
            }
        }
    }
    #endif

    private func posterCard(_ card: FederatedLibrary.Card, category: String?) -> some View {
        let hit = card.primary
        return VStack(alignment: .leading, spacing: 5) {
            cardFocus(card.id, category: category) {
                MediaTile(catalog: catalog(for: hit), item: hit.item,
                          accessibilityID: groupedCardIdentifier(hit.id, category: category)) { _ in select(hit) }
                    .accessibilityHint(location(of: card))
            }
            Text(location(of: card))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityHidden(true)
        }
        .id(card.id)
        .contextMenu { copyActions(card) }
    }

    @ViewBuilder private func results(_ cards: [FederatedLibrary.Card], category: String?) -> some View {
        switch options.layout {
        case .grid:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: CatalogLayout.gridMinimum), spacing: CatalogLayout.spacing)], spacing: 22) {
                ForEach(cards) { card in
                    posterCard(card, category: category)
                }
            }
        case .list:
            LazyVStack(spacing: 12) {
                ForEach(cards) { card in
                    let hit = card.primary
                    cardFocus(card.id, category: category) {
                        Button {
                            select(hit)
                        } label: {
                            HStack(spacing: 12) {
                                MediaArtwork(catalog: catalog(for: hit), item: hit.item)
                                    .frame(width: 46, height: 64)
                                    .clipShape(.rect(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hit.item.name).font(.headline)
                                    Text(location(of: card)).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        #if os(tvOS)
                        .buttonStyle(.card)
                        #else
                        .buttonStyle(.plain)
                        #endif
                        .accessibilityIdentifier(groupedCardIdentifier(hit.id, category: category) ?? "catalog.item.\(hit.item.id)")
                    }
                    .id(card.id)
                    .contextMenu { copyActions(card) }
                }
            }
        }
    }

    private func groupedCardIdentifier(_ id: FederatedLibrary.Card.ID, category: String?) -> String? {
        guard let category, let owner = group.members.firstIndex(where: { $0.session.accountID == id.account }) else { return nil }
        return "catalog.merged.\(category).owner.\(owner).item.\(id.item)"
    }

    private func cardFocus<Content: View>(_ id: FederatedLibrary.Card.ID, category: String?,
                                         @ViewBuilder content: () -> Content) -> some View {
        #if os(tvOS)
        content().focused($focusedCard, equals: CardOccurrence(cardID: id, category: category))
        #else
        content()
        #endif
    }

    @ViewBuilder private var browseActions: some View {
        Menu("View Options", systemImage: "line.3.horizontal.decrease") {
            #if os(tvOS)
            if !showsGroupedResults { layoutPicker }
            #else
            layoutPicker
            #endif
            if canGroupLibrary { LibraryGroupByMenu(grouping: preference(\.grouping)) }
            LibrarySortMenu(selection: preference(\.sort), supportsCriticRating: group.supportsCriticRating)
            if alphabetApplies { Toggle("Show Alphabet", isOn: preference(\.showsAlphabet)) }
            LibraryPlayedFilterMenu(filters: preference(\.filters))
            LibraryVideoFilterMenu(qualities: group.videoQualityOptions, features: group.videoFeatureOptions,
                                   sources: group.videoSourceOptions, seriesStatuses: group.seriesStatusOptions,
                                   filters: preference(\.filters))
            let facets = facetOptions.choices(for: facetSources)
            LibraryFacetFilterMenu(title: "Years", choices: facets.years, selection: preference(\.filters.years)) { String($0) }
            if !kidsModePolicy.enabled {
                LibraryFacetFilterMenu(title: "Genres", choices: facets.genres,
                                       selection: preference(\.filters.genres)) { $0 }
                LibraryRatingFilterMenu(contentRatings: facets.contentRatings, myRatings: group.myRatingOptions,
                                        filters: preference(\.filters))
                LibraryFacetFilterMenu(title: "Tags", choices: facets.tags,
                                       selection: preference(\.filters.tags)) { $0 }
                LibraryLanguageFilterMenu(title: "Audio Language", choices: facets.audioLanguages,
                                          selection: preference(\.filters.audioLanguages))
                LibraryLanguageFilterMenu(title: "Subtitle Language", choices: facets.subtitleLanguages,
                                          selection: preference(\.filters.subtitleLanguages))
            }
        }
        .accessibilityIdentifier("catalog.merged.view-options")
        if canJump {
            Button("Jump to Letter", systemImage: "textformat.abc") { showsAlphabetPicker = true }
                .accessibilityIdentifier("catalog.alphabet.jump")
                #if os(iOS)
                .popover(isPresented: $showsAlphabetPicker, arrowEdge: .top) {
                    alphabetPicker.presentationDetents([.medium])
                }
                #endif
        }
    }

    private var layoutPicker: some View {
        Picker("View As", selection: preference(\.layout)) {
            ForEach(LibraryBrowsingPreferences.Layout.allCases) { Text($0.rawValue).tag($0) }
        }
    }

    private var alphabetPicker: some View {
        LibraryAlphabetPicker { letter in
            #if os(tvOS)
            deferredTVJump = JumpRequest(letter: letter, query: query)
            showsAlphabetPicker = false
            #else
            showsAlphabetPicker = false
            jump(letter)
            #endif
        }
    }

    private func resetAlphabetJump() {
        pendingJump = nil
        scrollTarget = nil
        showsAlphabetPicker = false
    }

    private func jump(_ letter: String) {
        guard canJump else { return }
        scrollTarget = nil
        pendingJump = JumpRequest(letter: letter, query: query)
    }

    private func preference<Value>(_ path: WritableKeyPath<LibraryBrowsingPreferences.Options, Value>) -> Binding<Value> {
        Binding {
            options[keyPath: path]
        } set: { value in
            var updated = options
            updated[keyPath: path] = value
            var stored = LibraryBrowsingPreferences(data: browsingData)
            stored.save(updated, scope: scope)
            browsingData = stored.data
        }
    }

    @ViewBuilder private func copyActions(_ card: FederatedLibrary.Card) -> some View {
        if card.copies.count > 1 {
            ForEach(card.copies) { hit in
                Button("Open on \(hit.session.serverName)", systemImage: "server.rack") { select(hit) }
            }
        }
    }

    private func location(of card: FederatedLibrary.Card) -> String {
        let count = Set(card.copies.map(\.session.accountID)).count
        if count > 1 { return "\(count) servers" }
        return card.primary.session.serverName
    }

    private func catalog(for hit: FederatedSearch.Hit) -> CatalogModel {
        hit.session == catalog.server?.session ? catalog : CatalogModel(session: hit.session)
    }

    private func select(_ hit: FederatedSearch.Hit) {
        guard isAuthorized, accounts.federatedSearchSources.contains(hit.session),
              visibleCards.contains(where: { $0.copies.contains { $0.id == hit.id } }) else { return }
        if hit.session == catalog.server?.session {
            open(hit.item)
        } else {
            foreignSelection = accounts.federatedTitleSelection(hit)
        }
    }

    private func fetch(_ request: LoadRequest) async {
        guard !Task.isCancelled, request == loadRequest else { return }
        let current = request.query
        guard current.allowed else {
            pager = nil
            snapshot = nil
            loadedOptions = nil
            completedQuery = nil
            loading = false
            return
        }
        if loadedOptions != current.options {
            pager = nil
            snapshot = nil
            completedQuery = nil
            loadedOptions = current.options
        }

        if request.jump == nil, completedQuery == current, !request.fillsGroups || snapshot?.hasMore != true {
            loading = false
            return
        }
        loading = true
        defer {
            if !Task.isCancelled, request == loadRequest { loading = false }
        }
        if let jump = request.jump, jump.id != completedJumpID {
            let card = await LibraryAlphabet.findTarget(jump.letter, rows: { visibleCards }, item: { $0.primary.item },
                loadNextPage: { await loadNextPage(for: request) },
                isCurrent: { request == loadRequest })
            guard !Task.isCancelled, request == loadRequest else { return }
            completedJumpID = jump.id
            if let card { scrollTarget = ScrollTarget(jump: jump, cardID: card.id) }
        }
        if request.jump != nil, current.search.isEmpty || completedQuery == current { return }

        repeat {
            guard await loadNextPage(for: request) else { break }
        } while request.fillsGroups || !current.search.isEmpty
        guard !Task.isCancelled, request == loadRequest else { return }
        completedQuery = current
    }

    private func loadNextPage(for request: LoadRequest) async -> Bool {
        guard !Task.isCancelled, request == loadRequest, snapshot?.hasMore != false else { return false }
        let options = request.query.options
        var nextPager = pager ?? FederatedLibrary.Pager(group: options.group, sort: options.sort, filter: .all,
                                                        browseFilters: options.filters, includesGroupingMetadata: canGroupLibrary)
        do {
            let page = try await nextPager.next()
            guard !Task.isCancelled, request == loadRequest else { return false }
            pager = nextPager
            snapshot = page
            return true
        } catch {
            return false
        }
    }
}
