import SwiftUI

struct SeerrManagedShelvesView: View {
    let navigation: SeerrTitleNavigation

    @State private var shelves: [SeerrManagedShelf]?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        List {
            if let shelves {
                ForEach(shelves, id: \.homeRowID) { shelf in
                    SeerrManagedShelfLink(shelf: shelf, navigation: navigation)
                }
                if shelves.isEmpty {
                    ContentUnavailableView("No Server Shelves", systemImage: "rectangle.stack")
                }
            } else if let error {
                Text(error).foregroundStyle(.secondary)
                Button("Try Again") { retry += 1 }
            } else {
                ProgressView("Loading Shelves")
            }
        }
        .navigationTitle("Server Shelves")
        .task(id: retry) {
            error = nil
            do {
                let result = try await navigation.client.send(.managedShelves, as: SeerrManagedShelves.self)
                if !Task.isCancelled { shelves = result.shelves }
            } catch MediaServerError.http(let status) where status == 404 {
                if !Task.isCancelled { shelves = [] }
            } catch where !Task.isCancelled {
                self.error = error.localizedDescription
            } catch {}
        }
    }
}

struct SeerrManagedShelfLink: View {
    let shelf: SeerrManagedShelf
    let navigation: SeerrTitleNavigation
    var onHome = false

    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()

    private var accountID: String { navigation.client.server.session.accountID }
    private var isPinned: Bool { HomeLayout(data: layoutData).isEnabled(row: shelf.homeRowID, accountID: accountID) }

    var body: some View {
        NavigationLink {
            SeerrManagedShelfView(shelf: shelf, navigation: navigation)
        } label: {
            Label(shelf.title, systemImage: "rectangle.stack")
        }
        .accessibilityIdentifier(onHome ? "home.\(shelf.homeRowID)" : "seerr.shelf.\(shelf.id)")
        .contextMenu {
            Button(isPinned ? "Remove from Home" : "Add to Home", systemImage: isPinned ? "pin.slash" : "pin") {
                var layout = HomeLayout(data: layoutData)
                layout.setEnabled(!isPinned, row: shelf.homeRowID, accountID: accountID)
                layoutData = layout.data
            }
        }
    }
}

struct SeerrManagedHomeShelf: View {
    let shelf: SeerrManagedShelf
    let navigation: SeerrTitleNavigation

    @AppStorage(SeerrDiscoveryPreferences.storageKey) private var preferenceData = Data()
    @State private var items: [SeerrTitle] = []

    private var visibleItems: [SeerrTitle] {
        SeerrDiscoveryPreferences(data: preferenceData).contentPolicy(accountID: navigation.client.server.session.accountID)
            .visible(items)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SeerrManagedShelfLink(shelf: shelf, navigation: navigation, onHome: true)
                .font(.title2.bold())
                .padding(.horizontal, CatalogLayout.inset)
            if !visibleItems.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: CatalogLayout.spacing) {
                        ForEach(visibleItems.prefix(10)) { item in
                            navigation.titleLink(item)
                                .frame(width: CatalogLayout.gridMinimum * 1.7, alignment: .leading)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, CatalogLayout.inset)
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
            }
        }
        .task(id: shelf) {
            let page = try? await navigation.client.send(.managedShelf(shelf, page: 1), as: SeerrPage.self)
            if !Task.isCancelled { items = SeerrManagedShelf.displayTitles(page?.media ?? []) }
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }
}

struct SeerrManagedShelfView: View {
    let shelf: SeerrManagedShelf
    let navigation: SeerrTitleNavigation

    var body: some View {
        SeerrPagedTitlesView(title: shelf.title, navigation: navigation, moreIdentifier: "seerr.shelf.more") { page in
            .managedShelf(shelf, page: page)
        }
    }
}

struct SeerrPagedTitlesView: View {
    let title: String
    let navigation: SeerrTitleNavigation
    var kind: SeerrKind? = nil
    let moreIdentifier: String
    var initialPage: SeerrPage? = nil
    var initialResults: SeerrPagedTitleResults? = nil
    var excludesAvailable = false
    var browseResultFilter: SeerrBrowseResultFilter? = nil
    var isCurrent: @MainActor () -> Bool = { true }
    let endpoint: (Int) -> SeerrClient.Endpoint

    @AppStorage(SeerrDiscoveryPreferences.storageKey) private var preferenceData = Data()
    @State private var results = SeerrPagedTitleResults()
    @State private var started = false
    @State private var loading = false
    @State private var error: String?
    @State private var browsePageTask: Task<Void, Never>?

    private var visibleItems: [SeerrTitle] {
        let allowed = SeerrDiscoveryPreferences(data: preferenceData)
            .contentPolicy(accountID: navigation.client.server.session.accountID).visible(results.items)
        return browseResultFilter.map { filter in allowed.filter(filter.permits) } ?? allowed
    }

    var body: some View {
        if isCurrent() {
            List {
                ForEach(visibleItems) { navigation.titleLink($0, isCurrent: isCurrent) }
                if loading || !started {
                    ProgressView("Loading Titles")
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try Again", action: requestMore)
                } else if results.nextPage != nil {
                    Button("Load More", action: requestMore)
                        .accessibilityIdentifier(moreIdentifier)
                } else if visibleItems.isEmpty {
                    ContentUnavailableView("No Titles", systemImage: "film")
                }
            }
            .navigationTitle(title)
            .task {
                guard !started, isCurrent() else { return }
                if let initialResults {
                    results = initialResults
                    started = true
                } else if let initialPage {
                    results.append(initialPage, requestedPage: 1, kind: kind, excludesAvailable: excludesAvailable)
                    started = true
                } else {
                    await load()
                }
            }
            .onDisappear { browsePageTask?.cancel() }
        } else {
            ContentUnavailableView("Discovery Unavailable", systemImage: "lock")
        }
    }

    private func requestMore() {
        guard !loading else { return }
        let task = Task { await load() }
        if browseResultFilter != nil { browsePageTask = task }
    }

    private func load() async {
        guard !loading, isCurrent(), results.nextPage != nil else { return }
        loading = true
        error = nil
        let filtered = browseResultFilter?.isActive == true
        let initialMatches = visibleItems.count
        defer {
            loading = false
            if !Task.isCancelled { started = true }
        }
        do {
            for _ in 0..<(filtered ? 6 : 1) {
                guard isCurrent(), let page = results.nextPage else { return }
                try Task.checkCancellation()
                let response = try await navigation.client.send(endpoint(page), as: SeerrPage.self)
                try Task.checkCancellation()
                guard isCurrent() else { return }
                if filtered, let reportedPage = response.page, reportedPage != page {
                    throw MediaServerError.invalidResponse
                }
                results.append(response, requestedPage: page, kind: kind, excludesAvailable: excludesAvailable)
                if response.resultCount == 0 || visibleItems.count - initialMatches >= 10 { break }
            }
        } catch where !Task.isCancelled && isCurrent() {
            self.error = error.localizedDescription
        } catch {}
    }
}

@MainActor
@Observable
final class SeerrManagedHome {
    private(set) var client: SeerrClient?
    private(set) var shelves: [SeerrManagedShelf] = []
    private(set) var context: MoonbaseFeatureContext?
    private var loadID: UUID?
    private let watchlist = SeerrWatchlistState()

    var navigation: SeerrTitleNavigation? {
        client.map { SeerrTitleNavigation(client: $0, user: nil, watchlist: watchlist) }
    }

    func shelf(for id: String) -> SeerrManagedShelf? {
        shelves.first { $0.homeRowID == id }
    }

    func load(server: MediaServer?, companion: PlexMoonbaseEndpoint? = nil, allowed: Bool) async {
        let id = UUID()
        loadID = id
        guard allowed, let server, let context = MoonbaseFeatureContext(session: server.session, companion: companion) else {
            self.context = nil
            client = nil
            shelves = []
            return
        }
        if self.context != context {
            self.context = context
            client = nil
            shelves = []
        }
        let client = SeerrClient(server: server, companion: context.companion)
        let status = try? await client.establishAccount()
        guard !Task.isCancelled, loadID == id else { return }
        guard status?.enabled == true, status?.authenticated == true else {
            self.client = nil
            shelves = []
            return
        }
        let shelves = await client.loadManagedShelves()
        guard !Task.isCancelled, loadID == id else { return }
        self.client = client
        self.shelves = shelves
    }
}
