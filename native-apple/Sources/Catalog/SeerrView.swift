import SwiftUI

struct SeerrView: View {
    let client: SeerrClient
    let status: SeerrAccountStatus
    let accountIsCurrent: @MainActor @Sendable () -> Bool
    let librarySearch: SearchView

    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(\.refreshSeerrNotificationAccess) private var refreshNotificationAccess
    @State private var authenticated: Bool?
    @State private var term = ""
    @State private var submittedSearch = false
    @State private var issueUser: SeerrIssueUser?
    @State private var watchlist = SeerrWatchlistState()

    private var canAccessSeerr: Bool {
        kidsModePolicy.allows(.requests) && !SeerrAccountState.shared.isSignedOut(client.accountScope)
            && (authenticated ?? status.authenticated ?? false)
    }

    var body: some View {
        Group {
            if !kidsModePolicy.allows(.requests) {
                ContentUnavailableView("Discovery Unavailable", systemImage: "lock")
            } else if canAccessSeerr {
                SeerrDiscoveryView(client: client, issueUser: issueUser, watchlist: watchlist,
                                   account: SeerrDiscoverSettingsView.Account(client: client,
                                       displayName: issueUser?.displayTitle ?? status.displayName, isCurrent: accountIsCurrent),
                                   librarySearch: librarySearch, term: $term, submittedSearch: $submittedSearch)
                    #if os(tvOS)
                    .searchable(text: $term, prompt: "Movies and TV")
                    #else
                    .searchable(text: $term, placement: .navigationBarDrawer(displayMode: .always), prompt: "Movies and TV")
                    #endif
                    .onSubmit(of: .search) { submittedSearch.toggle() }
                    .toolbar {
                        ToolbarItem {
                            NavigationLink {
                                SeerrWatchlistView(client: client, issueUser: issueUser, watchlist: watchlist)
                            } label: {
                                Label("Watchlist", systemImage: "bookmark")
                            }
                            .accessibilityIdentifier("seerr.watchlist")
                        }
                        ToolbarItem {
                            NavigationLink {
                                SeerrRequestsView(client: client, initialUser: issueUser, watchlist: watchlist,
                                                  isCurrent: { accountIsCurrent() && canAccessSeerr })
                            } label: {
                                Label("Requests", systemImage: "list.bullet")
                            }
                            .accessibilityIdentifier("seerr.requests")
                        }
                        if let issueUser, issueUser.canAccessIssues {
                            ToolbarItem {
                                NavigationLink {
                                    SeerrIssuesView(client: client, user: issueUser)
                                } label: {
                                    Label("Issues", systemImage: "exclamationmark.bubble")
                                }
                                .accessibilityIdentifier("seerr.issues")
                            }
                        }
                    }
            } else {
                SeerrSignInView(client: client, accountIsCurrent: accountIsCurrent) {
                    authenticated = true
                    refreshNotificationAccess()
                }
            }
        }
        .navigationTitle("Discover")
        .task(id: canAccessSeerr) {
            guard canAccessSeerr else {
                issueUser = nil
                watchlist = SeerrWatchlistState()
                term = ""
                submittedSearch = false
                return
            }
            let user = try? await client.send(.issueUser, as: SeerrIssueUser.self)
            if !Task.isCancelled { issueUser = user }
        }
    }
}

private struct SeerrSignInView: View {
    let client: SeerrClient
    let accountIsCurrent: @MainActor @Sendable () -> Bool
    let completion: () -> Void

    @State private var mode = SeerrClient.LoginMode.local
    @State private var username = ""
    @State private var password = ""
    @State private var waiting = false
    @State private var error: String?

    private var isPlex: Bool { client.server.session.kind == .plex }

    var body: some View {
        Form {
            if isPlex {
                Section {
                    Button("Continue with Plex", systemImage: "person.crop.circle.badge.checkmark") {
                        Task { await signIn(usingPlex: true) }
                    }
                    .disabled(waiting)
                }
            }
            Section("Sign In to Seerr") {
                if !isPlex {
                    Picker("Account", selection: $mode) {
                        ForEach(SeerrClient.LoginMode.allCases) { Text($0.title).tag($0) }
                    }
                }
                TextField(mode == .local ? "Email" : "Username", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                SecureField("Password", text: $password)
                    .textContentType(.password)
                Button("Sign In", systemImage: "person.crop.circle.badge.checkmark") {
                    Task { await signIn() }
                }
                .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty || waiting)
                if waiting { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
    }

    private func signIn(usingPlex: Bool = false) async {
        guard !waiting, accountIsCurrent() else { return }
        waiting = true
        defer { waiting = false }
        error = nil
        do {
            if usingPlex {
                let status = try await client.signInWithPlex()
                guard status.authenticated == true else { throw SeerrServiceError.rejected }
            } else {
                try await client.signIn(username: username, password: password, mode: mode)
            }
            guard accountIsCurrent() else { return }
            password = ""
            completion()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct SeerrDiscoveryView: View {
    let client: SeerrClient
    let issueUser: SeerrIssueUser?
    let watchlist: SeerrWatchlistState
    let account: SeerrDiscoverSettingsView.Account
    let librarySearch: SearchView
    @Binding var term: String
    @Binding var submittedSearch: Bool

    @AppStorage(SeerrDiscoveryPreferences.storageKey) private var preferenceData = Data()
    @AppStorage(SeerrDiscoverShelfPreferences.storageKey) private var shelfPreferenceData = Data()
    @State private var feed = Feed.trending
    @State private var shelvesRefresh = 0
    @State private var managedShelvesRetry = 0
    @State private var managedShelvesResult: (request: ManagedShelvesRequest, phase: SeerrInlineManagedShelvesPhase)?
    @State private var trendingShelfRetry = 0
    @State private var trendingShelfResult: (request: TrendingShelfRequest, phase: SeerrDiscoverPreviewPhase)?
    @State private var movies = SeerrBrowseOptions()
    @State private var series = SeerrBrowseOptions()
    @State private var showsFilters = false
    @State private var items: [SeerrTitle] = []
    @State private var nextPage: Int?
    @State private var error: String?
    @State private var loading = true
    @State private var moreTask: Task<Void, Never>?
    @State private var requestID: UUID?

    private enum Feed: String, CaseIterable, Identifiable {
        case trending, shelves, recentlyAdded, recentRequests, movies, series, upcomingMovies, upcomingSeries

        var id: Self { self }
        var title: String {
            switch self {
            case .trending: "Trending"
            case .shelves: "Shelves"
            case .recentlyAdded: "Recently Added"
            case .recentRequests: "Recent Requests"
            case .movies: "Movies"
            case .series: "TV Series"
            case .upcomingMovies: "Upcoming Movies"
            case .upcomingSeries: "Upcoming TV Series"
            }
        }

        var filterKind: SeerrKind? {
            switch self {
            case .movies: .movie
            case .series: .tv
            default: nil
            }
        }

        var recentSource: SeerrRecentDiscovery? {
            switch self {
            case .recentlyAdded: .recentlyAdded
            case .recentRequests: .recentRequests
            default: nil
            }
        }

        func endpoint(options: SeerrBrowseOptions, page: Int) -> SeerrClient.Endpoint? {
            switch self {
            case .trending: .discover(page: page)
            case .shelves, .recentlyAdded, .recentRequests: nil
            case .movies: .browse(kind: .movie, options: options, page: page)
            case .series: .browse(kind: .tv, options: options, page: page)
            case .upcomingMovies: .upcoming(kind: .movie, page: page)
            case .upcomingSeries: .upcoming(kind: .tv, page: page)
            }
        }
    }

    private struct Query: Equatable {
        let term: String
        let submitted: Bool
        let feed: Feed
        let options: SeerrBrowseOptions

        func endpoint(page: Int) -> SeerrClient.Endpoint? {
            term.isEmpty ? feed.endpoint(options: options, page: page) : .search(term, page: page)
        }
    }

    private struct ManagedShelvesRequest: Equatable {
        let access: SeerrDiscoverShelfAccess
        let refresh: Int
        let retry: Int
    }

    private struct TrendingShelfRequest: Equatable {
        let access: SeerrDiscoverShelfAccess
        let refresh: Int
        let retry: Int
    }

    private var availableFeeds: [Feed] {
        Feed.allCases.filter { source in
            switch source {
            case .shelves: shelvesAccess != nil
            case .recentlyAdded: issueUser?.canViewRecentlyAdded == true
            case .recentRequests: (issueUser?.id ?? 0) > 0
            default: true
            }
        }
    }

    private var activeOptions: SeerrBrowseOptions {
        switch feed.filterKind {
        case .movie: movies
        case .tv: series
        case nil: SeerrBrowseOptions()
        }
    }

    private var query: Query {
        let search = term.trimmingCharacters(in: .whitespacesAndNewlines)
        return Query(term: search, submitted: submittedSearch, feed: search.isEmpty ? feed : .trending,
                     options: search.isEmpty ? activeOptions : SeerrBrowseOptions())
    }

    private var accountID: String { client.server.session.accountID }
    private var visibleTitles: [SeerrTitle] {
        SeerrDiscoveryPreferences(data: preferenceData).contentPolicy(accountID: accountID).visible(items)
    }

    private var shelfNavigation: SeerrTitleNavigation {
        SeerrTitleNavigation(client: client, user: issueUser, watchlist: watchlist)
    }

    private var requestAccountIsCurrent: (@MainActor @Sendable () -> Bool)? {
        guard let shelvesAccess else { return nil }
        let isCurrent = account.isCurrent
        return { shelvesAccess.isCurrent(isCurrent) }
    }

    private var canSearchLibraries: Bool {
        account.isCurrent() && !SeerrAccountState.shared.isSignedOut(client.accountScope)
    }

    private var shelvesAccess: SeerrDiscoverShelfAccess? {
        let state = SeerrAccountState.shared
        guard account.isCurrent(), !state.blocks(client.accountScope), let issueUser else { return nil }
        return SeerrDiscoverShelfAccess(client: client, user: issueUser, revision: state.authorizationID(for: client.accountScope))
    }

    private var managedShelvesRequest: ManagedShelvesRequest? {
        guard query.term.isEmpty, feed == .shelves, let shelvesAccess else { return nil }
        return ManagedShelvesRequest(access: shelvesAccess, refresh: shelvesRefresh, retry: managedShelvesRetry)
    }

    private var shelfRows: [SeerrDiscoverShelfPreferences.Row] {
        guard let shelvesAccess else { return [] }
        return SeerrDiscoverShelfPreferences(data: shelfPreferenceData).eligibleRows(for: shelvesAccess).filter(\.enabled)
    }

    private var trendingShelfRequest: TrendingShelfRequest? {
        guard query.term.isEmpty, feed == .shelves, let shelvesAccess,
              shelfRows.contains(where: { $0.shelf == .shortcuts || $0.shelf == .trending }) else { return nil }
        return TrendingShelfRequest(access: shelvesAccess, refresh: shelvesRefresh, retry: trendingShelfRetry)
    }

    var body: some View {
        let managedRequest = managedShelvesRequest
        let trendingRequest = trendingShelfRequest
        List {
            if canSearchLibraries {
                Section {
                    NavigationLink {
                        if canSearchLibraries {
                            librarySearch
                        } else {
                            ContentUnavailableView("Search Unavailable", systemImage: "lock")
                        }
                    } label: {
                        Label("Search Libraries and Requests", systemImage: "magnifyingglass")
                    }
                    .accessibilityIdentifier("seerr.discovery.search-libraries")
                }
            }
            if query.term.isEmpty { discoverControls }
            if query.term.isEmpty, feed == .shelves {
                if let shelvesAccess {
                    SeerrDiscoverShelvesView(access: shelvesAccess, watchlist: watchlist,
                                             accountIsCurrent: account.isCurrent, refresh: shelvesRefresh,
                                             managedPhase: managedShelvesResult?.request == managedRequest
                                                 ? managedShelvesResult?.phase ?? .loading : .loading,
                                             retryManagedShelves: { managedShelvesRetry += 1 },
                                             rows: shelfRows,
                                             trending: trendingShelfResult?.request == trendingRequest
                                                 ? trendingShelfResult?.phase ?? .loading : .loading,
                                             retryTrending: { trendingShelfRetry += 1 })
                        .id(shelvesAccess.scope)
                }
            } else {
                feedTitles
            }
        }
        .onChange(of: availableFeeds) { _, available in
            if !available.contains(feed) { feed = .trending }
        }
        .task(id: query) {
            moreTask?.cancel()
            let current = query
            items = []
            nextPage = nil
            error = nil
            loading = true
            if current.term.isEmpty, current.feed == .shelves { return }
            if !current.term.isEmpty {
                do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
            }
            await load(page: 1, current: current)
        }
        .task(id: managedRequest) { await loadManagedShelves(managedRequest) }
        .task(id: trendingRequest) { await loadTrendingShelf(trendingRequest) }
        #if os(iOS)
        .refreshable {
            moreTask?.cancel()
            if query.term.isEmpty, feed == .shelves {
                shelvesRefresh += 1
            } else {
                await load(page: 1, current: query)
            }
        }
        #endif
        .onDisappear { moreTask?.cancel() }
        .sheet(isPresented: $showsFilters) {
            if let kind = feed.filterKind {
                SeerrDiscoveryFiltersView(client: client, kind: kind, options: activeOptions) { options in
                    if kind == .tv { series = options } else { movies = options }
                }
            }
        }
    }

    private func loadManagedShelves(_ request: ManagedShelvesRequest?) async {
        guard !Task.isCancelled, request == managedShelvesRequest else { return }
        guard let request else {
            managedShelvesResult = nil
            return
        }
        guard managedShelvesResult?.request != request, request.access.isCurrent(account.isCurrent) else { return }
        let phase: SeerrInlineManagedShelvesPhase
        do {
            let settings = try await request.access.client.send(.managedShelves, as: SeerrManagedShelves.self)
            phase = .loaded(settings.shelves)
        } catch MediaServerError.http(let status) where status == 403 || status == 404 {
            phase = .loaded([])
        } catch {
            phase = .failed
        }
        guard !Task.isCancelled, request == managedShelvesRequest, request.access.isCurrent(account.isCurrent) else { return }
        managedShelvesResult = (request, phase)
    }

    private func loadTrendingShelf(_ request: TrendingShelfRequest?) async {
        guard let request, request == trendingShelfRequest, trendingShelfResult?.request != request,
              request.access.isCurrent(account.isCurrent) else { return }
        let phase: SeerrDiscoverPreviewPhase
        do {
            phase = .loaded(try await SeerrDiscoverShelf.trending.load(using: request.access))
        } catch {
            phase = .failed
        }
        guard !Task.isCancelled, request == trendingShelfRequest, request.access.isCurrent(account.isCurrent) else { return }
        trendingShelfResult = (request, phase)
    }

    @ViewBuilder private var feedTitles: some View {
        Section(query.term.isEmpty ? feed.title : "Search Results") {
            ForEach(visibleTitles) { item in
                NavigationLink {
                    SeerrTitleView(client: client, initial: item, issueUser: issueUser, sharedWatchlist: watchlist,
                                   requestAccountIsCurrent: requestAccountIsCurrent)
                } label: {
                    SeerrTitleRow(item: item)
                }
                .accessibilityIdentifier("seerr.discovery.item.\(item.id)")
            }
        }
        if loading {
            ProgressView("Loading Titles")
        } else if let error {
            Text(error).foregroundStyle(.secondary)
            Button("Try Again") { reload(page: items.isEmpty ? 1 : nextPage ?? 1) }
        } else if let nextPage {
            Button("Load More") { reload(page: nextPage) }
        } else if visibleTitles.isEmpty {
            ContentUnavailableView(query.term.isEmpty ? "No Titles" : "No Search Results",
                                   systemImage: query.term.isEmpty ? "film" : "magnifyingglass")
        }
    }

    private var discoverControls: some View {
        Section {
            Picker("Browse", selection: $feed) {
                ForEach(availableFeeds) { source in Text(source.title).tag(source) }
            }
            .accessibilityIdentifier("seerr.discovery.feed")
            if feed == .trending {
                NavigationLink {
                    SeerrManagedShelvesView(navigation: shelfNavigation)
                } label: {
                    Label("Server Shelves", systemImage: "rectangle.stack")
                }
                .accessibilityIdentifier("seerr.shelves")
                NavigationLink {
                    SeerrCompanyDirectoryView(kind: .studio, navigation: shelfNavigation)
                } label: {
                    Label("Studios", systemImage: "film")
                }
                .accessibilityIdentifier("seerr.discovery.studios")
                NavigationLink {
                    SeerrCompanyDirectoryView(kind: .network, navigation: shelfNavigation)
                } label: {
                    Label("Networks", systemImage: "tv")
                }
                .accessibilityIdentifier("seerr.discovery.networks")
            }
            if feed.filterKind != nil {
                Button("Sort and Filter", systemImage: "line.3.horizontal.decrease.circle") {
                    showsFilters = true
                }
                .accessibilityIdentifier("seerr.discovery.filters")
            }
            NavigationLink {
                SeerrDiscoverSettingsView(accountID: accountID, account: account, shelvesAccess: shelvesAccess)
            } label: {
                Label("Discover Settings", systemImage: "gearshape")
            }
            .accessibilityIdentifier("seerr.discovery.settings")
        }
    }

    private func reload(page: Int) {
        moreTask?.cancel()
        moreTask = Task { await load(page: page, current: query) }
    }

    private func load(page: Int, current: Query) async {
        guard current == query else { return }
        let id = UUID()
        requestID = id
        loading = true
        error = nil
        defer { if requestID == id, current == query { loading = false } }
        do {
            if current.term.isEmpty, let source = current.feed.recentSource {
                guard let user = issueUser else { throw MediaServerError.http(403) }
                let recent = try await client.recentDiscovery(source, user: user)
                guard !Task.isCancelled, requestID == id, current == query, issueUser?.id == user.id else { return }
                items = recent
                nextPage = nil
                return
            }
            guard let endpoint = current.endpoint(page: page) else { return }
            let result = try await client.send(endpoint, as: SeerrPage.self)
            guard !Task.isCancelled, requestID == id, current == query else { return }
            let existing = page == 1 ? [] : items
            var seen = Set(existing.map(\.id))
            items = existing + result.media.filter { seen.insert($0.id).inserted }
            nextPage = page < (result.totalPages ?? page) ? page + 1 : nil
        } catch where !Task.isCancelled && requestID == id && current == query {
            self.error = error.localizedDescription
        } catch {}
    }
}

struct SeerrTitleRow: View {
    let item: SeerrTitle

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: item.posterURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: "film").foregroundStyle(.secondary)
            }
            .frame(width: 42, height: 60)
            .background(.fill.secondary, in: .rect(cornerRadius: 5))
            .clipShape(.rect(cornerRadius: 5))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.headline)
                Text([item.kind?.title, item.year, item.libraryLabel].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct SeerrTitleView: View {
    let client: SeerrClient
    let initial: SeerrTitle
    var issueUser: SeerrIssueUser? = nil
    var sharedWatchlist: SeerrWatchlistState? = nil
    var requestAccountIsCurrent: (@MainActor @Sendable () -> Bool)? = nil
    var acceptsScopedDetail: ((SeerrTitle) -> Bool)? = nil

    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var localWatchlist = SeerrWatchlistState()

    @State private var loadedIssueUser: SeerrIssueUser?
    @State private var sheet: Sheet?
    @State private var issueReported = false
    @State private var submittedMovies: Set<SeerrRequestQuality> = []
    @State private var submittedSeasons: [SeerrRequestQuality: Set<Int>] = [:]
    @State private var requestSent = false
    @State private var detail: SeerrTitleDetails?
    @State private var related: [SeerrRelatedGroup: SeerrPage] = [:]
    @State private var publicSettings: SeerrPublicSettings?
    @State private var availableItem: MediaItem?
    @State private var message: String?
    @State private var requestRevision = 0
    @State private var confirmedCancellation: SeerrOwnedPendingRequest?
    @State private var arrQueue = SeerrArrQueueState()

    private var arrClient: SeerrArrQueueClient { client.arrQueueClient }
    private var arrTarget: SeerrArrTarget? { kidsModePolicy.allows(.requests) ? title.arrQueueTarget : nil }

    private enum Sheet: Identifiable {
        case request(SeerrRequestQuality)
        case issue

        var id: String {
            switch self {
            case .request(let quality): "request:\(quality.rawValue)"
            case .issue: "issue"
            }
        }
    }

    private var title: SeerrTitle { detail?.title ?? initial }
    private var effectiveUser: SeerrIssueUser? { issueUser ?? loadedIssueUser }
    private var watchlist: SeerrWatchlistState { sharedWatchlist ?? localWatchlist }
    private var requestPolicy: SeerrRequestPolicy? {
        guard kidsModePolicy.allows(.requests), let detail, let effectiveUser else { return nil }
        return SeerrRequestPolicy(title: detail.title, user: effectiveUser, settings: publicSettings,
                                  submittedMovies: submittedMovies, submittedSeasons: submittedSeasons)
    }
    private var canCancelOwnedRequests: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && client.server.session.kind == .jellyfin &&
            kidsModePolicy.allows(.requests) && requestAccountIsCurrent?() == true
        #else
        false
        #endif
    }
    private var ownedPendingRequests: [SeerrOwnedPendingRequest] {
        guard canCancelOwnedRequests, let detail, detail.title.id == initial.id, let effectiveUser else { return [] }
        return SeerrOwnedPendingRequest.candidates(in: detail.title, for: effectiveUser, account: client.accountScope)
    }
    private var isSaved: Bool {
        watchlist.contains(title, fallback: detail?.title.onUserWatchlist ?? initial.onUserWatchlist ?? false)
    }

    var body: some View {
        Form {
            Section {
                SeerrTitleRow(item: title)
                if let overview = title.overview, !overview.isEmpty { Text(overview) }
                if let availableItem {
                    NavigationLink(value: availableItem) {
                        Label("Open in Library", systemImage: "play.circle")
                    }
                }
            }

            if kidsModePolicy.allows(.requests), let collection = detail?.collection {
                Section {
                    NavigationLink {
                        SeerrCollectionView(client: client, reference: collection, initialUser: effectiveUser, watchlist: watchlist)
                    } label: {
                        Label(collection.title, systemImage: "film.stack")
                    }
                    .accessibilityIdentifier("seerr.title.collection")
                }
            }

            if kidsModePolicy.allows(.requests), title.kind != nil, detail != nil || initial.onUserWatchlist != nil {
                Section {
                    Button(isSaved ? "Remove from Watchlist" : "Add to Watchlist",
                           systemImage: isSaved ? "bookmark.fill" : "bookmark") {
                        Task { await updateWatchlist() }
                    }
                    .disabled(watchlist.isChanging(title))
                    .accessibilityIdentifier("seerr.title.watchlist")
                }
            }

            if kidsModePolicy.allows(.requests), let media = title.mediaInfo {
                let standard = media.downloadProgress(quality: .hd)
                let ultraHD = media.downloadProgress(quality: .ultraHD)
                if arrQueue.hasStatus(fallback: standard) || ultraHD != nil {
                    Section("Downloads") {
                        SeerrArrDownloadRows(tracker: arrQueue, fallback: standard, quality: .hd, client: arrClient)
                        if let ultraHD { SeerrDownloadProgressView(progress: ultraHD, quality: .ultraHD) }
                    }
                }
            }

            if let requestPolicy {
                SeerrRequestControls(policy: requestPolicy, requestSent: requestSent, pendingCancellations: ownedPendingRequests,
                                     isCancelling: confirmedCancellation != nil, select: { sheet = .request($0) },
                                     cancel: { confirmedCancellation = $0 })
            }

            if effectiveUser?.canCreateIssues == true, title.issueMediaID != nil {
                Section {
                    Button("Report an Issue", systemImage: "exclamationmark.bubble") {
                        sheet = .issue
                    }
                    .accessibilityIdentifier("seerr.issue.report")
                }
            }

            supplementalSections
        }
        .navigationTitle(title.name)
        .task(id: requestRevision) { await load() }
        .task(id: confirmedCancellation) {
            if let confirmedCancellation { await cancelOwnedRequest(confirmedCancellation) }
        }
        .task(id: title.mediaInfo?.tracksDownloads == true) {
            guard kidsModePolicy.allows(.requests), title.mediaInfo?.tracksDownloads == true else { return }
            while !Task.isCancelled, title.mediaInfo?.tracksDownloads == true {
                guard (try? await Task.sleep(for: SeerrDownloadProgress.refreshInterval)) != nil else { return }
                await load(silently: true)
            }
        }
        .task(id: arrTarget) {
            await arrQueue.track(SeerrArrQueueState.Scope(target: arrTarget), using: arrClient)
        }
        .task { await loadRelated() }
        .task {
            let settings = try? await client.send(.publicSettings, as: SeerrPublicSettings.self)
            if !Task.isCancelled { publicSettings = settings }
        }
        .task {
            guard issueUser == nil else { return }
            let user = try? await client.send(.issueUser, as: SeerrIssueUser.self)
            if !Task.isCancelled { loadedIssueUser = user }
        }
        .sheet(item: $sheet, onDismiss: {
            if issueReported {
                issueReported = false
                message = "Issue reported."
            }
        }) { selection in
            switch selection {
            case .request(let quality):
                if let policy = requestPolicy, let kind = title.kind {
                    SeerrRequestForm(client: client, kind: kind, quality: quality, initialPolicy: policy) { selection in
                        requestSubmitted(quality, selection: selection)
                    }
                }
            case .issue:
                if let mediaID = title.issueMediaID, let kind = initial.kind {
                    SeerrIssueReportView(client: client, title: title, mediaID: mediaID, kind: kind) { issueReported = true }
                }
            }
        }
        .alert("Discover", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    @ViewBuilder
    private var supplementalSections: some View {
        if kidsModePolicy.allows(.requests), let kind = title.kind {
            let navigation = SeerrTitleNavigation(client: client, user: effectiveUser, watchlist: watchlist)
            if let detail {
                if let streaming = detail.streaming(userRegion: effectiveUser?.streamingRegion,
                                                    serverRegion: publicSettings?.streamingRegion) {
                    SeerrStreamingSection(availability: streaming)
                }
                SeerrTitleCreditsSections(details: detail, navigation: navigation)
            }
            ForEach(SeerrRelatedGroup.allCases, id: \.self) { group in
                if let page = related[group] {
                    SeerrTitleRelatedSection(origin: initial, kind: kind, group: group, page: page, navigation: navigation)
                }
            }
        }
    }

    private func loadRelated() async {
        guard kidsModePolicy.allows(.requests), let kind = initial.kind else { return }
        let id = initial.tmdbID
        async let recommendations = try? client.send(.related(kind: kind, id: id, group: .recommendations, page: 1), as: SeerrPage.self)
        async let similar = try? client.send(.related(kind: kind, id: id, group: .similar, page: 1), as: SeerrPage.self)
        let (recommendationPage, similarPage) = await (recommendations, similar)
        guard !Task.isCancelled else { return }
        related[.recommendations] = recommendationPage
        related[.similar] = similarPage
    }

    private func load(silently: Bool = false) async {
        guard let kind = initial.kind else { return }
        let revision = requestRevision
        do {
            let data = try await client.send(.detail(kind: kind, id: initial.tmdbID), as: SeerrTitleDetails.self)
            try Task.checkCancellation()
            guard revision == requestRevision, acceptsScopedDetail?(data.title) != false else { return }
            detail = data
            if let itemID = data.title.mediaInfo?.jellyfinMediaId, !itemID.isEmpty {
                availableItem = try? await client.server.item(itemID)
            }
        } catch where !Task.isCancelled && !silently {
            message = error.localizedDescription
        } catch {}
    }

    private func requestSubmitted(_ quality: SeerrRequestQuality, selection: SeerrRequestSelection) {
        switch selection {
        case .movie:
            submittedMovies.insert(quality)
        case .allSeasons:
            let seasons = requestPolicy?.eligibleSeasonNumbers(for: quality) ?? []
            submittedSeasons[quality, default: []].formUnion(seasons)
        case .seasons(let seasons):
            submittedSeasons[quality, default: []].formUnion(seasons)
        }
        requestSent = true
        requestRevision += 1
    }

    private func cancelOwnedRequest(_ request: SeerrOwnedPendingRequest) async {
        defer { if confirmedCancellation == request { confirmedCancellation = nil } }
        guard canCancelOwnedRequests, ownedPendingRequests.contains(request) else { return }
        do {
            let updated = try await client.cancelOwnedPendingRequest(request) {
                canCancelOwnedRequests && initial.id == request.titleID && confirmedCancellation == request
            }
            detail = updated
            switch request.kind {
            case .movie:
                submittedMovies.remove(request.quality)
            case .tv:
                let remaining = (submittedSeasons[request.quality] ?? []).subtracting(request.seasons)
                submittedSeasons[request.quality] = request.seasons.isEmpty || remaining.isEmpty ? nil : remaining
            }
            requestSent = !submittedMovies.isEmpty || !submittedSeasons.isEmpty
            requestRevision += 1
        } catch is CancellationError {
        } catch where !Task.isCancelled && canCancelOwnedRequests {
            requestRevision += 1
            message = error.localizedDescription
        } catch {}
    }

    private func updateWatchlist() async {
        guard kidsModePolicy.allows(.requests) else { return }
        do {
            try await watchlist.set(!isSaved, for: title) { endpoint in _ = try await client.send(endpoint) }
        } catch where !Task.isCancelled {
            message = error.localizedDescription
        } catch {}
    }

}
