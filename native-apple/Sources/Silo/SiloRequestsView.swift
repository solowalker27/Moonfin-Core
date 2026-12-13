#if os(iOS)
import SwiftUI

struct SiloRequestsLink: View {
    let client: SiloClient
    let profile: SiloClient.ProfileIdentity
    let onSessionError: (any Error) -> Bool
    var initialQuery: String? = nil
    var accessibilityID = "silo.requests.open"

    @State private var showsRequests = false

    var body: some View {
        Button("Requests", systemImage: "tray") { showsRequests = true }
            .accessibilityIdentifier(accessibilityID)
            .sheet(isPresented: $showsRequests) {
                NavigationStack {
                    SiloRequestsSearch(client: client, profile: profile, onSessionError: onSessionError, initialQuery: initialQuery)
                }
            }
    }
}

private struct SiloRequestsSearch: View {
    private struct Search: Equatable {
        let text: String
        let page: Int
        let attempt = UUID()
    }

    let client: SiloClient
    let profile: SiloClient.ProfileIdentity
    let onSessionError: (any Error) -> Bool
    let initialQuery: String?

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var didSeedSearch = false
    @State private var requested: Search?
    @State private var completed: Search?
    @State private var titles: [SiloRequestTitle] = []
    @State private var nextPage: Int?
    @State private var access: Bool?
    @State private var errorMessage: String?

    private var searchTerm: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearching: Bool { requested != completed }

    var body: some View {
        Group {
            if access == true {
                results
                    .searchable(text: $input, prompt: "Search Requests")
                    .onSubmit(of: .search) {
                        if !searchTerm.isEmpty { requested = Search(text: searchTerm, page: 1) }
                    }
                    .onChange(of: searchTerm) { _, term in
                        if requested?.text != term { clear() }
                    }
            } else if let errorMessage {
                ContentUnavailableView("Requests Unavailable", systemImage: "tray", description: Text(errorMessage))
            } else if access == false {
                ContentUnavailableView("Requests Unavailable", systemImage: "tray")
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Requests")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            if access == true {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink {
                        SiloMyRequests(client: client, profile: profile, onSessionError: onSessionError, onAccessLost: loseAccess)
                    } label: {
                        Label("My Requests", systemImage: "tray.full")
                    }
                    .accessibilityIdentifier("silo.requests.history.open")
                }
            }
        }
        .task { await checkAccess() }
        .task(id: requested) { if let requested { await search(requested) } }
    }

    private var results: some View {
        List {
            if requested == nil {
                NavigationLink {
                    SiloRequestsDiscover(client: client, profile: profile, onSessionError: onSessionError, onAccessLost: loseAccess)
                } label: {
                    Label("Discover", systemImage: "safari")
                }
                .accessibilityIdentifier("silo.requests.discover.open")
                NavigationLink {
                    SiloRequestsWatchlistView(client: client, profile: profile, onSessionError: onSessionError, onAccessLost: loseAccess)
                } label: {
                    Label("Watchlist", systemImage: "bookmark")
                }
                .accessibilityIdentifier("silo.requests.watchlist.open")
                ContentUnavailableView("Search Requests", systemImage: "magnifyingglass")
            }
            ForEach(titles) { title in
                SiloRequestsTitleLink(client: client, title: title, profile: profile,
                                      accessibilityID: "silo.requests.result." + title.id.accessibilityKey,
                                      onSessionError: onSessionError, onAccessLost: loseAccess)
            }
            if isSearching {
                ProgressView()
            } else if let errorMessage, let requested {
                Text(errorMessage).foregroundStyle(.secondary)
                Button("Try Again") { self.requested = Search(text: requested.text, page: requested.page) }
            } else if let nextPage, let requested {
                Button("Load More") { self.requested = Search(text: requested.text, page: nextPage) }
                    .accessibilityIdentifier("silo.requests.more")
            } else if requested != nil, titles.isEmpty {
                ContentUnavailableView.search(text: searchTerm)
            }
        }
    }

    private func clear() {
        requested = nil
        completed = nil
        titles = []
        nextPage = nil
        errorMessage = nil
    }

    private func loseAccess() {
        clear()
        access = false
    }

    private func checkAccess() async {
        do {
            let allowed = try await client.requestsAvailable(forProfile: profile)
            guard !Task.isCancelled, await client.activeProfile == profile else { return }
            guard allowed else {
                loseAccess()
                return
            }
            access = true
            if !didSeedSearch, let initialQuery, !initialQuery.isEmpty {
                didSeedSearch = true
                input = initialQuery
                requested = Search(text: initialQuery, page: 1)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, await client.activeProfile == profile, !onSessionError(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func search(_ search: Search) async {
        guard requested == search, completed != search else { return }
        errorMessage = nil
        if search.page == 1 { titles = [] }
        defer { if requested == search, !Task.isCancelled { completed = search } }
        do {
            let page = try await client.searchRequests(search.text, page: search.page, forProfile: profile)
            guard !Task.isCancelled, await client.activeProfile == profile, requested == search else { return }
            var seen = Set(titles.map(\.id))
            titles += page.items.filter { seen.insert($0.id).inserted }
            nextPage = page.nextPage
        } catch is CancellationError {
            return
        } catch SiloClientError.http(403) {
            guard !Task.isCancelled, await client.activeProfile == profile, requested == search else { return }
            loseAccess()
        } catch {
            guard !Task.isCancelled, await client.activeProfile == profile, requested == search, !onSessionError(error) else { return }
            errorMessage = error.localizedDescription
        }
    }
}

private struct SiloRequestsTitleLink: View {
    let client: SiloClient
    let title: SiloRequestTitle
    let profile: SiloClient.ProfileIdentity
    let accessibilityID: String
    let onSessionError: (any Error) -> Bool
    let onAccessLost: () -> Void
    var showsMetadata = false
    var onWatchlistChange: (() -> Void)? = nil

    var body: some View {
        NavigationLink {
            SiloRequestsDetail(client: client, selectedID: title.id, selectedTitle: title.title, profile: profile,
                               allowsSubmission: true, onSessionError: onSessionError, onAccessLost: onAccessLost,
                               onWatchlistChange: onWatchlistChange)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title.title)
                HStack {
                    Text(title.id.kind.label)
                    if showsMetadata {
                        if let year = title.displayYear { Text(verbatim: String(year)) }
                        if let rating = title.contentRating, !rating.isEmpty { Text(verbatim: rating) }
                    }
                }
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier(accessibilityID)
    }
}

private struct SiloRequestsWatchlistView: View {
    private enum Phase {
        case waiting, loaded([SiloRequestTitle]), unavailable, failed(String)
    }

    let client: SiloClient
    let profile: SiloClient.ProfileIdentity
    let onSessionError: (any Error) -> Bool
    let onAccessLost: () -> Void

    @State private var phase = Phase.waiting
    @State private var loading = false
    @State private var reload = UUID()
    @State private var completedReload: UUID?
    @State private var needsRefresh = false

    var body: some View {
        content
            .navigationTitle("Watchlist")
            .onAppear {
                if needsRefresh {
                    needsRefresh = false
                    reload = UUID()
                }
            }
            .task(id: reload) { [scheduled = reload] in
                guard completedReload != scheduled else { return }
                await load()
                if !Task.isCancelled { completedReload = scheduled }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .waiting:
            ProgressView()
        case .loaded(let titles):
            List(titles) { title in
                SiloRequestsTitleLink(client: client, title: title, profile: profile,
                                      accessibilityID: "silo.requests.watchlist." + title.id.accessibilityKey,
                                      onSessionError: onSessionError, onAccessLost: loseAccess, showsMetadata: true,
                                      onWatchlistChange: { needsRefresh = true })
            }
            .overlay {
                if titles.isEmpty { ContentUnavailableView("Watchlist Is Empty", systemImage: "bookmark") }
            }
            .refreshable { await load() }
        case .unavailable:
            ContentUnavailableView("Requests Unavailable", systemImage: "tray")
        case .failed(let message):
            ContentUnavailableView {
                Label("Watchlist", systemImage: "bookmark")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") {
                    phase = .waiting
                    reload = UUID()
                }
            }
        }
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let watchlist = try await client.requestWatchlist(forProfile: profile)
            let active = await client.activeProfile
            guard !Task.isCancelled, active == profile else { return }
            phase = .loaded(watchlist.items)
        } catch is CancellationError {
            return
        } catch SiloClientError.http(403) {
            let active = await client.activeProfile
            guard !Task.isCancelled, active == profile else { return }
            loseAccess()
        } catch {
            let active = await client.activeProfile
            guard !Task.isCancelled, active == nil || active == profile, !onSessionError(error) else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    private func loseAccess() {
        phase = .unavailable
        onAccessLost()
    }
}

private struct SiloRequestsDiscover: View {
    private enum Category: String, CaseIterable, Identifiable {
        case trending, popular

        var id: Self { self }
        var title: LocalizedStringKey { self == .trending ? "Trending" : "Popular" }

        var feeds: [SiloRequestDiscoverFeed] {
            switch self {
            case .trending: [.trendingMovies, .trendingSeries]
            case .popular: [.popularMovies, .popularSeries]
            }
        }
    }

    let client: SiloClient
    let profile: SiloClient.ProfileIdentity
    let onSessionError: (any Error) -> Bool
    let onAccessLost: () -> Void

    @State private var group = Category.trending
    @State private var windows: [SiloRequestDiscoverFeed: SiloRequestDiscoverWindow] = [:]
    @State private var unavailable = false

    var body: some View {
        content
            .navigationTitle("Discover")
    }

    @ViewBuilder
    private var content: some View {
        if unavailable {
            ContentUnavailableView("Requests Unavailable", systemImage: "tray")
        } else {
            List {
                Picker("Discover", selection: $group) {
                    ForEach(Category.allCases) { group in
                        Text(group.title).tag(group)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("silo.requests.discover.group")
                ForEach(group.feeds) { feed in
                    SiloRequestsDiscoverFeedView(client: client, window: window(for: feed), profile: profile,
                                                 onSessionError: onSessionError, onAccessLost: loseAccess)
                }
            }
        }
    }

    private func window(for feed: SiloRequestDiscoverFeed) -> Binding<SiloRequestDiscoverWindow> {
        Binding {
            windows[feed] ?? SiloRequestDiscoverWindow(feed: feed)
        } set: { windows[feed] = $0 }
    }

    private func loseAccess() {
        unavailable = true
        windows.removeAll()
        onAccessLost()
    }
}

private struct SiloRequestsDiscoverFeedView: View {
    private struct PageRequest: Equatable {
        let page: Int
        private let attempt = UUID()
    }

    let client: SiloClient
    @Binding var window: SiloRequestDiscoverWindow
    let profile: SiloClient.ProfileIdentity
    let onSessionError: (any Error) -> Bool
    let onAccessLost: () -> Void

    @State private var requested: PageRequest?
    @State private var completed: PageRequest?
    @State private var errorMessage: String?

    private var title: LocalizedStringKey { window.feed.kind == .movie ? "Movies" : "Series" }
    private var accessibilityPrefix: String { "silo.requests.discover." + window.feed.rawValue + "." }

    var body: some View {
        Section(title) {
            ForEach(window.items) { title in
                SiloRequestsTitleLink(client: client, title: title, profile: profile,
                                      accessibilityID: accessibilityPrefix + title.id.accessibilityKey,
                                      onSessionError: onSessionError, onAccessLost: onAccessLost)
            }
            if requested != completed || (window.nextPage == 1 && errorMessage == nil) {
                ProgressView()
            } else if let errorMessage, let requested {
                Text(errorMessage).foregroundStyle(.secondary)
                Button("Try Again") { self.requested = PageRequest(page: requested.page) }
            } else if let nextPage = window.nextPage, nextPage > 1 {
                Button("Load More") { requested = PageRequest(page: nextPage) }
                    .accessibilityIdentifier(accessibilityPrefix + "more")
            } else if window.nextPage == nil, window.items.isEmpty {
                Text("No Titles Available").foregroundStyle(.secondary)
            }
        }
        .task(id: requested) {
            if let requested {
                await load(requested)
            } else if window.nextPage == 1 {
                requested = PageRequest(page: 1)
            }
        }
    }

    private func load(_ request: PageRequest) async {
        guard requested == request, completed != request else { return }
        let feed = window.feed
        errorMessage = nil
        defer { if requested == request, !Task.isCancelled { completed = request } }
        do {
            let page = try await client.discoverRequests(feed, page: request.page, forProfile: profile)
            guard !Task.isCancelled, requested == request, await client.activeProfile == profile else { return }
            window.apply(page)
        } catch is CancellationError {
            return
        } catch SiloClientError.http(403) {
            guard !Task.isCancelled, requested == request, await client.activeProfile == profile else { return }
            onAccessLost()
        } catch {
            guard !Task.isCancelled, requested == request, await client.activeProfile == profile, !onSessionError(error) else { return }
            errorMessage = error.localizedDescription
        }
    }
}

private struct SiloMyRequests: View {
    let client: SiloClient
    let profile: SiloClient.ProfileIdentity
    let onSessionError: (any Error) -> Bool
    let onAccessLost: () -> Void

    @State private var history = SiloRequestHistory()
    @State private var loaded = false
    @State private var loading = false
    @State private var unavailable = false
    @State private var errorMessage: String?
    @State private var failedCursor: String?
    @State private var pageTask: Task<Void, Never>?
    @State private var cancellationTask: Task<Void, Never>?
    @State private var pendingCancellations: Set<String> = []
    @State private var candidate: SiloRequestHistoryEntry?
    @State private var confirmsCancellation = false
    @State private var cancellationError: String?
    @State private var showsCancellationError = false

    var body: some View {
        Group {
            if unavailable {
                ContentUnavailableView("Requests Unavailable", systemImage: "tray")
            } else {
                List {
                    ForEach(history.entries, content: row)
                    if loading || cancellationTask != nil {
                        ProgressView()
                    } else if let errorMessage {
                        Text(errorMessage).foregroundStyle(.secondary)
                        Button("Try Again") { startLoading(failedCursor) }
                    } else if let cursor = history.nextCursor {
                        Button("Load More") { startLoading(cursor) }
                            .accessibilityIdentifier("silo.requests.history.more")
                    } else if loaded, history.entries.isEmpty {
                        ContentUnavailableView("No Requests", systemImage: "tray")
                    }
                }
                .refreshable { await load(cursor: nil) }
            }
        }
        .navigationTitle("My Requests")
        .task {
            if !loaded {
                await load(cursor: nil)
            } else {
                pendingCancellations = await client.pendingCancellationIDs(forProfile: profile)
            }
        }
        .onDisappear {
            pageTask?.cancel()
            cancellationTask?.cancel()
        }
        .alert("Cancel Request?", isPresented: $confirmsCancellation, presenting: candidate) { entry in
            Button("Keep Request", role: .cancel) {}
            Button("Cancel Request", role: .destructive) { runCancellation(entry, checkingOnly: false) }
        } message: { entry in
            Text(entry.title)
        }
        .alert("Request Cancellation", isPresented: $showsCancellationError) {
            Button("OK", role: .cancel) {}
        } message: {
            if let cancellationError { Text(cancellationError) }
        }
    }

    private func row(_ entry: SiloRequestHistoryEntry) -> some View {
        historyLink(entry)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) { cancellationAction(entry) }
            .accessibilityActions { cancellationAction(entry) }
    }

    @ViewBuilder
    private func cancellationAction(_ entry: SiloRequestHistoryEntry) -> some View {
        if entry.canCancel {
            if pendingCancellations.contains(entry.id) {
                Button("Check Cancellation") { runCancellation(entry, checkingOnly: true) }
                    .accessibilityIdentifier("silo.requests.history.check-cancellation." + entry.id)
                    .disabled(loading || cancellationTask != nil)
            } else {
                Button("Cancel Request") {
                    candidate = entry
                    confirmsCancellation = true
                }
                .tint(.red)
                .accessibilityIdentifier("silo.requests.history.cancel." + entry.id)
                .disabled(loading || cancellationTask != nil)
            }
        }
    }

    private func historyLink(_ entry: SiloRequestHistoryEntry) -> some View {
        NavigationLink {
            SiloRequestsDetail(client: client, selectedID: entry.titleID, selectedTitle: entry.title, profile: profile,
                               allowsSubmission: false, onSessionError: onSessionError, onAccessLost: loseAccess)
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title)
                    Text(entry.titleID.kind.label).font(.subheadline).foregroundStyle(.secondary)
                    if !entry.seasons.isEmpty {
                        Text("Seasons \(entry.seasons.map(String.init).joined(separator: ", "))")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(entry.status?.label ?? "Unknown").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("silo.requests.history.row." + entry.id)
    }

    private func startLoading(_ cursor: String?) {
        guard pageTask == nil, !loading else { return }
        pageTask = Task {
            defer { pageTask = nil }
            await load(cursor: cursor)
        }
    }

    private func load(cursor: String?) async {
        guard !loading, !unavailable, cancellationTask == nil else { return }
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let page = try await client.myRequests(cursor: cursor, forProfile: profile)
            let pending = await client.pendingCancellationIDs(forProfile: profile)
            guard !Task.isCancelled, !unavailable, await client.activeProfile == profile else { return }
            history.apply(page, requestedCursor: cursor)
            pendingCancellations = pending
            loaded = true
        } catch is CancellationError {
            return
        } catch SiloClientError.http(403) {
            guard !Task.isCancelled, await client.activeProfile == profile else { return }
            loseAccess()
        } catch {
            guard !Task.isCancelled, await client.activeProfile == profile, !onSessionError(error) else { return }
            failedCursor = cursor
            errorMessage = error.localizedDescription
        }
    }

    private func runCancellation(_ entry: SiloRequestHistoryEntry, checkingOnly: Bool) {
        candidate = nil
        guard !unavailable, !loading, cancellationTask == nil else { return }
        cancellationTask = Task {
            defer { cancellationTask = nil }
            do {
                let record: SiloRequestHistoryEntry
                if checkingOnly {
                    guard let confirmed = try await client.checkRequestCancellation(entry, forProfile: profile) else {
                        throw SiloRequestCancellationError.unconfirmed("")
                    }
                    record = confirmed
                } else {
                    record = try await client.cancelOwnedRequest(entry, forProfile: profile)
                }
                guard !Task.isCancelled, await client.activeProfile == profile else { return }
                pendingCancellations.remove(entry.id)
                history.update(record)
            } catch is CancellationError {
                return
            } catch SiloClientError.http(403) {
                guard !Task.isCancelled, await client.activeProfile == profile else { return }
                loseAccess()
            } catch {
                let pending = await client.pendingCancellationIDs(forProfile: profile)
                let active = await client.activeProfile
                guard !Task.isCancelled else { return }
                if active == nil {
                    _ = onSessionError(error)
                    return
                }
                guard active == profile, !onSessionError(error) else { return }
                pendingCancellations = pending
                cancellationError = error.localizedDescription
                showsCancellationError = true
            }
        }
    }

    private func loseAccess() {
        pageTask?.cancel()
        cancellationTask?.cancel()
        history = SiloRequestHistory()
        pendingCancellations = []
        candidate = nil
        confirmsCancellation = false
        unavailable = true
        onAccessLost()
    }
}

private struct SiloRequestWatchlistAction: View {
    let client: SiloClient
    let title: SiloRequestTitle.ID
    let profile: SiloClient.ProfileIdentity
    let initiallyIncluded: Bool
    let onSessionError: (any Error) -> Bool
    let onAccessLost: () -> Void
    let onChange: (() -> Void)?

    @State private var included: Bool?
    @State private var needsReadback = false
    @State private var confirmsRemoval = false
    @State private var work: Task<Void, Never>?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if needsReadback {
                Button("Check Watchlist", systemImage: "arrow.clockwise") { update(included: nil) }
                    .accessibilityIdentifier("silo.requests.watchlist.change.check")
            } else if included ?? initiallyIncluded {
                Button("Remove from Watchlist", systemImage: "bookmark.slash") { confirmsRemoval = true }
                    .accessibilityIdentifier("silo.requests.watchlist.change.remove")
            } else {
                Button("Add to Watchlist", systemImage: "bookmark") { update(included: true) }
                    .accessibilityIdentifier("silo.requests.watchlist.change.add")
            }
        }
        .disabled(work != nil)
        .task {
            let pending = await client.pendingWatchlistChange(title, forProfile: profile)
            if !Task.isCancelled { needsReadback = pending != nil }
        }
        .onDisappear { work?.cancel() }
        .alert("Remove from Watchlist?", isPresented: $confirmsRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove from Watchlist", role: .destructive) { update(included: false) }
        }
        .alert("Watchlist", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func update(included desired: Bool?) {
        guard work == nil else { return }
        work = Task {
            defer { work = nil }
            do {
                let confirmed: Bool
                if let desired {
                    confirmed = try await client.setRequestWatchlist(title, included: desired, forProfile: profile)
                } else {
                    guard let result = try await client.checkWatchlistChange(title, forProfile: profile) else {
                        throw SiloWatchlistChangeError.unconfirmed("")
                    }
                    confirmed = result
                }
                let active = await client.activeProfile
                guard !Task.isCancelled, active == profile else { return }
                included = confirmed
                needsReadback = false
                onChange?()
            } catch is CancellationError {
                return
            } catch SiloClientError.http(403) {
                let active = await client.activeProfile
                guard !Task.isCancelled, active == profile else { return }
                onAccessLost()
            } catch {
                let pending = await client.pendingWatchlistChange(title, forProfile: profile)
                let active = await client.activeProfile
                guard !Task.isCancelled, active == nil || active == profile, !onSessionError(error) else { return }
                needsReadback = pending != nil
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct SiloRequestsDetail: View {
    private enum Action {
        case submit(SiloRequestSelection)
        case checkStatus
    }

    let client: SiloClient
    let selectedID: SiloRequestTitle.ID
    let selectedTitle: String
    let profile: SiloClient.ProfileIdentity
    let allowsSubmission: Bool
    let onSessionError: (any Error) -> Bool
    let onAccessLost: () -> Void
    var onWatchlistChange: (() -> Void)? = nil

    @State private var title: SiloRequestTitle?
    @State private var unavailable = false
    @State private var errorMessage: String?
    @State private var attempt = UUID()
    @State private var confirmsMovieRequest = false
    @State private var choosesSeasons = false
    @State private var latestReceipt: SiloRequestReceipt?
    @State private var confirmedSeasons: [Int: SiloRequestTitle.Status] = [:]
    @State private var submission: Task<Void, Never>?
    @State private var submissionError: String?
    @State private var checksRequestStatus = false
    @State private var libraryOpening: SiloRequestLibraryOpening?
    @State private var libraryWork: Task<Void, Never>?
    @State private var libraryError: String?

    private var eligibleSeasons: Set<Int> {
        guard let title, title.canRequestSeries else { return [] }
        return title.eligibleSeasonNumbers.subtracting(confirmedSeasons.keys)
    }

    private var requestErrorTitle: LocalizedStringKey { selectedID.kind == .movie ? "Movie Request" : "Series Request" }

    var body: some View {
        Group {
            if let title {
                List {
                    LabeledContent("Type") { Text(title.id.kind.label) }
                    if let year = title.year { LabeledContent("Year") { Text(verbatim: String(year)) } }
                    if let status = latestReceipt?.status ?? title.requestStatus {
                        LabeledContent("Status") { Text(status.label) }
                            .accessibilityIdentifier("silo.requests.detail.status")
                    }
                    if let overview = title.overview, !overview.isEmpty { Text(overview) }
                    if let contentID = title.libraryContentID {
                        Button("Open in Library", systemImage: "play.circle") { openLibrary(contentID) }
                            .accessibilityIdentifier("silo.requests.library.open")
                            .disabled(libraryWork != nil)
                    }
                    if allowsSubmission {
                        requestAction(for: title)
                        if let included = title.isOnWatchlist {
                            SiloRequestWatchlistAction(client: client, title: title.id, profile: profile, initiallyIncluded: included,
                                                       onSessionError: onSessionError, onAccessLost: loseAccess,
                                                       onChange: onWatchlistChange)
                        }
                    }
                    if submission != nil { ProgressView() }
                    if !title.seasons.isEmpty { seasonStatuses(title.seasons) }
                }
            } else if unavailable {
                ContentUnavailableView("Requests Unavailable", systemImage: "tray")
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Requests Unavailable", systemImage: "tray")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Try Again") { attempt = UUID() }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(title?.title ?? selectedTitle)
        .task(id: attempt) { await load() }
        .onDisappear {
            submission?.cancel()
            libraryWork?.cancel()
        }
        .navigationDestination(isPresented: Binding(
            get: { libraryOpening != nil }, set: { if !$0 { libraryOpening = nil } }
        )) {
            if let libraryOpening {
                SiloTitleView(client: client, summary: libraryOpening.title, onSessionError: onSessionError,
                              requestOpening: libraryOpening)
            }
        }
        .sheet(isPresented: $choosesSeasons) {
            if let title {
                SiloSeasonRequestPicker(seasons: title.seasons, eligible: eligibleSeasons, confirmed: confirmedSeasons) { numbers in
                    choosesSeasons = false
                    updateRequest(.submit(.series(numbers)))
                }
            }
        }
        .alert("Open in Library", isPresented: Binding(
            get: { libraryError != nil }, set: { if !$0 { libraryError = nil } }
        )) {
            Button("OK", role: .cancel) { libraryError = nil }
        } message: {
            Text(libraryError ?? "")
        }
        .alert("Request Movie?", isPresented: $confirmsMovieRequest) {
            Button("Cancel", role: .cancel) {}
            Button("Request Movie") { updateRequest(.submit(.movie)) }
        } message: {
            Text("Send a request for \(title?.title ?? selectedTitle)?")
        }
        .alert(requestErrorTitle, isPresented: Binding(
            get: { submissionError != nil }, set: { if !$0 { submissionError = nil } }
        )) {
            Button("OK", role: .cancel) { submissionError = nil }
        } message: {
            Text(submissionError ?? "")
        }
    }

    @ViewBuilder
    private func requestAction(for title: SiloRequestTitle) -> some View {
        if checksRequestStatus {
            Button("Check Request Status", systemImage: "arrow.clockwise") { updateRequest(.checkStatus) }
                .disabled(submission != nil)
        } else if title.canRequestMovie, latestReceipt == nil {
            Button("Request Movie", systemImage: "plus") { confirmsMovieRequest = true }
                .disabled(submission != nil)
                .accessibilityIdentifier("silo.requests.movie.submit")
        } else if !eligibleSeasons.isEmpty {
            Button("Request Seasons", systemImage: "plus") { choosesSeasons = true }
                .disabled(submission != nil)
                .accessibilityIdentifier("silo.requests.series.choose")
        }
    }

    private func seasonStatuses(_ seasons: [SiloRequestSeason]) -> some View {
        Section("Seasons") {
            ForEach(seasons) { season in
                LabeledContent("Season \(season.number)") {
                    Text(season.state.label(confirmed: confirmedSeasons[season.number]))
                }
                .accessibilityIdentifier("silo.requests.series.season.\(season.number)")
            }
        }
    }

    private func openLibrary(_ contentID: String) {
        guard libraryWork == nil else { return }
        libraryWork = Task {
            defer { libraryWork = nil }
            do {
                let opening = try await client.openRequestLibraryTitle(selectedID, contentID: contentID, forProfile: profile)
                let active = await client.activeProfile
                guard !Task.isCancelled, active == profile else { return }
                libraryOpening = opening
            } catch is CancellationError {
                return
            } catch SiloClientError.http(403) {
                let active = await client.activeProfile
                guard !Task.isCancelled, active == profile else { return }
                loseAccess()
            } catch {
                let active = await client.activeProfile
                guard !Task.isCancelled, active == nil || active == profile, !onSessionError(error) else { return }
                libraryError = error.localizedDescription
            }
        }
    }

    private func load() async {
        errorMessage = nil
        do {
            let details = try await client.requestTitle(selectedID, forProfile: profile)
            let pending: SiloRequestSelection? = if allowsSubmission {
                await client.pendingRequestStatus(selectedID, forProfile: profile)
            } else {
                nil
            }
            guard !Task.isCancelled, await client.activeProfile == profile else { return }
            title = details
            if let pending, let verified = details.viewerRequest(matching: pending) {
                record(verified)
            } else {
                checksRequestStatus = pending != nil
            }
        } catch is CancellationError {
            return
        } catch SiloClientError.http(403) {
            guard !Task.isCancelled, await client.activeProfile == profile else { return }
            loseAccess()
        } catch {
            guard !Task.isCancelled, await client.activeProfile == profile, !onSessionError(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func loseAccess() {
        title = nil
        unavailable = true
        onAccessLost()
    }

    private func record(_ receipt: SiloRequestReceipt) {
        latestReceipt = receipt
        for season in receipt.seasons { confirmedSeasons[season] = receipt.status }
        checksRequestStatus = false
    }

    private func updateRequest(_ action: Action) {
        guard allowsSubmission, submission == nil, let title else { return }
        switch action {
        case .submit(.movie): guard title.canRequestMovie, latestReceipt == nil, !checksRequestStatus else { return }
        case .submit(.series(let seasons)):
            guard !seasons.isEmpty, seasons.isSubset(of: eligibleSeasons), !checksRequestStatus else { return }
        case .checkStatus: guard checksRequestStatus else { return }
        }
        submission = Task {
            defer { submission = nil }
            do {
                let receipt: SiloRequestReceipt
                switch action {
                case .submit(.movie):
                    receipt = try await client.submitMovieRequest(title.id, forProfile: profile)
                case .submit(.series(let seasons)):
                    receipt = try await client.submitSeriesRequest(title.id, seasons: seasons, forProfile: profile)
                case .checkStatus:
                    guard let verified = try await client.checkRequestStatus(title.id, forProfile: profile) else {
                        throw SiloRequestSubmissionError.unconfirmed("")
                    }
                    receipt = verified
                }
                guard !Task.isCancelled, await client.activeProfile == profile else { return }
                record(receipt)
            } catch is CancellationError {
                return
            } catch {
                let pending = await client.pendingRequestStatus(title.id, forProfile: profile)
                let active = await client.activeProfile
                guard !Task.isCancelled else { return }
                if active == nil {
                    _ = onSessionError(error)
                    return
                }
                guard active == profile, !onSessionError(error) else { return }
                checksRequestStatus = pending != nil
                submissionError = error.localizedDescription
            }
        }
    }
}

private struct SiloSeasonRequestPicker: View {
    let seasons: [SiloRequestSeason]
    let eligible: Set<Int>
    let confirmed: [Int: SiloRequestTitle.Status]
    let onConfirm: (Set<Int>) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<Int> = []

    var body: some View {
        NavigationStack {
            List(seasons) { season in
                let isSelected = selected.contains(season.number)
                Button {
                    if isSelected { selected.remove(season.number) }
                    else { selected.insert(season.number) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Season \(season.number)")
                            Text(season.state.label(confirmed: confirmed[season.number])).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if eligible.contains(season.number) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!eligible.contains(season.number))
                .accessibilityIdentifier("silo.requests.season.pick.\(season.number)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            .navigationTitle("Select Seasons")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("silo.requests.series.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Request Selected Seasons") { onConfirm(selected) }
                        .disabled(selected.isEmpty)
                        .accessibilityIdentifier("silo.requests.series.confirm")
                }
            }
        }
    }
}

private extension SiloRequestSeason.State {
    func label(confirmed: SiloRequestTitle.Status?) -> LocalizedStringKey {
        switch self {
        case .requestable:
            switch confirmed {
            case .pending, .approved, .processing: "Requested"
            case .available, .partiallyAvailable, .declined, .cancelled, .failed: confirmed?.label ?? "Unavailable"
            case nil: "Available to Request"
            }
        case .requested: "Requested"
        case .owned: "Available"
        case .partlyOwned: "Partially Available"
        case .unavailable: "Unavailable"
        }
    }
}

private extension SiloRequestTitle.Kind {
    var label: LocalizedStringKey { self == .movie ? "Movie" : "Series" }
}

private extension SiloRequestTitle.Status {
    var label: LocalizedStringKey {
        switch self {
        case .pending: "Pending"
        case .approved: "Approved"
        case .processing: "Processing"
        case .available: "Available"
        case .declined: "Declined"
        case .cancelled: "Cancelled"
        case .failed: "Failed"
        case .partiallyAvailable: "Partially Available"
        }
    }
}
#endif
