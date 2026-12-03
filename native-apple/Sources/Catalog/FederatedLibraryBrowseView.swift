import SwiftUI

struct FederatedLibraryBrowseView: View {
    let group: FederatedLibrary.Group
    let catalog: CatalogModel
    let accounts: Accounts
    let open: (MediaItem) -> Void

    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(LibraryBrowsingPreferences.storageKey) private var browsingData = Data()
    @State private var pager: FederatedLibrary.Pager?
    @State private var loadedOptions: LoadOptions?
    @State private var snapshot: FederatedLibrary.Snapshot?
    @State private var loading = false
    @State private var pageRequest = 0
    @State private var retryRequest = 0
    @State private var search = ""
    @State private var foreignSelection: FederatedSearch.Hit?
    @State private var yearOptions = LibraryYearOptions()

    private struct LoadOptions: Equatable {
        let filters: LibraryBrowseFilters
        let sort: LibrarySort
        let retryRequest: Int
    }

    private struct Query: Equatable {
        let allowed: Bool
        let options: LoadOptions
        let search: String
        let pageRequest: Int
    }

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

    private var yearSources: [LibraryYearFacets.Source] {
        guard isAuthorized else { return [] }
        return group.members.map { .init(session: $0.session, parentID: $0.libraryID, itemTypes: group.kind.itemType) }
    }

    private var query: Query {
        Query(allowed: isAuthorized, options: LoadOptions(filters: options.filters, sort: options.sort, retryRequest: retryRequest),
              search: search.trimmingCharacters(in: .whitespacesAndNewlines), pageRequest: pageRequest)
    }

    var body: some View {
        Group {
            if !isAuthorized {
                ContentUnavailableView("Open Servers Have Changed", systemImage: "server.rack",
                                       description: Text("Return to Libraries to see the servers you can browse."))
            } else {
                let cards = snapshot?.cards.filter { $0.matches(query.search) } ?? []
                ScrollView {
                    if let snapshot, snapshot.failedServerCount > 0, !snapshot.allSourcesUnavailable {
                        Label("Some servers couldn’t be browsed.", systemImage: "wifi.exclamationmark")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if !cards.isEmpty {
                        results(cards)
                    } else if loading {
                        ProgressView("Loading Titles")
                    } else if snapshot?.allSourcesUnavailable == true {
                        ContentUnavailableView {
                            Label("Library Unavailable", systemImage: "wifi.exclamationmark")
                        } actions: {
                            Button("Try Again") { retryRequest += 1 }
                        }
                    } else if snapshot != nil {
                        if query.search.isEmpty {
                            ContentUnavailableView("No Titles", systemImage: group.kind.icon)
                        } else {
                            ContentUnavailableView.search(text: query.search)
                        }
                    }
                    if !cards.isEmpty && loading {
                        ProgressView()
                    } else if snapshot?.hasMore == true && query.search.isEmpty {
                        Button("Load More") { pageRequest += 1 }
                            .padding()
                    }
                }
                .contentMargins(.horizontal, CatalogLayout.inset, for: .scrollContent)
                .contentMargins(.bottom, CatalogLayout.inset, for: .scrollContent)
                .toolbar { optionsMenu }
                .searchable(text: $search, prompt: "Filter \(group.kind.title)")
                #if os(iOS)
                .refreshable { retryRequest += 1 }
                #endif
            }
        }
        .navigationTitle(group.kind.title)
        .modifier(FederatedTitleGate(accounts: accounts, tab: .libraries, selection: $foreignSelection))
        .task(id: query) { await fetch(query) }
        .task(id: yearSources) { await yearOptions.load(sources: yearSources) }
    }

    @ViewBuilder private func results(_ cards: [FederatedLibrary.Card]) -> some View {
        switch options.layout {
        case .grid:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: CatalogLayout.gridMinimum), spacing: CatalogLayout.spacing)], spacing: 22) {
                ForEach(cards) { card in
                    let hit = card.primary
                    VStack(alignment: .leading, spacing: 5) {
                        MediaTile(catalog: catalog(for: hit), item: hit.item) { _ in select(hit) }
                            .accessibilityHint(location(of: card))
                        Text(location(of: card))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityHidden(true)
                    }
                    .contextMenu { copyActions(card) }
                }
            }
        case .list:
            LazyVStack(spacing: 12) {
                ForEach(cards) { card in
                    let hit = card.primary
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
                    .contextMenu { copyActions(card) }
                }
            }
        }
    }

    private var optionsMenu: some View {
        Menu("View Options", systemImage: "line.3.horizontal.decrease") {
            Picker("View As", selection: preference(\.layout)) {
                ForEach(LibraryBrowsingPreferences.Layout.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("Sort By", selection: preference(\.sort)) {
                ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
            }
            LibraryPlayedFilterMenu(filters: preference(\.filters))
            LibraryYearFilterMenu(choices: yearOptions.choices(for: yearSources), selection: preference(\.filters.years))
        }
        .accessibilityIdentifier("catalog.merged.view-options")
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
        guard isAuthorized, accounts.federatedSearchSources.contains(hit.session) else { return }
        if hit.session == catalog.server?.session {
            open(hit.item)
        } else {
            foreignSelection = hit
        }
    }

    private func fetch(_ request: Query) async {
        guard request.allowed, !Task.isCancelled else { return }
        if loadedOptions != request.options {
            pager = nil
            snapshot = nil
            loadedOptions = request.options
        }
        guard snapshot?.hasMore != false else {
            loading = false
            return
        }
        var nextPager = pager ?? FederatedLibrary.Pager(group: group, sort: request.options.sort, filter: .all,
                                                        browseFilters: request.options.filters)
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            repeat {
                let page = try await nextPager.next()
                guard !Task.isCancelled, request == query else { return }
                pager = nextPager
                snapshot = page
            } while snapshot?.hasMore == true && !request.search.isEmpty
        } catch {}
    }
}
