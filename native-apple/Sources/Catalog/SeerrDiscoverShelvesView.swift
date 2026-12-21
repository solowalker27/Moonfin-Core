import SwiftUI

enum SeerrInlineManagedShelvesPhase {
    case loading
    case loaded([SeerrManagedShelf])
    case failed
}

enum SeerrDiscoverPreviewPhase {
    case loading
    case loaded([SeerrTitle])
    case failed

    var titles: [SeerrTitle]? {
        if case .loaded(let titles) = self { return titles }
        return nil
    }
}

struct SeerrDiscoverShelvesView: View {
    let access: SeerrDiscoverShelfAccess
    let watchlist: SeerrWatchlistState
    let accountIsCurrent: @MainActor @Sendable () -> Bool
    let refresh: Int
    let managedPhase: SeerrInlineManagedShelvesPhase
    let retryManagedShelves: () -> Void

    let rows: [SeerrDiscoverShelfPreferences.Row]
    let trending: SeerrDiscoverPreviewPhase
    let retryTrending: () -> Void

    var body: some View {
        if access.isCurrent(accountIsCurrent) {
            if rows.isEmpty, case .loaded(let shelves) = managedPhase, shelves.isEmpty {
                ContentUnavailableView("No Shelves Selected", systemImage: "rectangle.stack")
            }
            ForEach(rows) { row in
                if row.shelf == .shortcuts {
                    SeerrDiscoverShortcutsView(access: access, watchlist: watchlist, accountIsCurrent: accountIsCurrent,
                                               titles: trending.titles ?? [])
                } else if let source = row.shelf.categorySource {
                    SeerrDiscoverCategoryShelfPreview(shelf: row.shelf, source: source, access: access,
                                                      watchlist: watchlist, accountIsCurrent: accountIsCurrent,
                                                      refresh: refresh)
                } else {
                    SeerrDiscoverShelfPreview(shelf: row.shelf, access: access, watchlist: watchlist,
                                              accountIsCurrent: accountIsCurrent, refresh: refresh,
                                              sharedSource: row.shelf == .trending ? (trending, retryTrending) : nil)
                }
            }
            switch managedPhase {
            case .loading:
                Section("Server Shelves") { ProgressView("Loading Shelves") }
            case .loaded(let shelves):
                ForEach(shelves, id: \.homeRowID) { shelf in
                    SeerrDiscoverManagedShelfPreview(shelf: shelf, access: access, watchlist: watchlist,
                                                     accountIsCurrent: accountIsCurrent, refresh: refresh)
                }
            case .failed:
                Section("Server Shelves") {
                    Button("Try Again", systemImage: "arrow.clockwise", action: retryManagedShelves)
                        .accessibilityIdentifier("seerr.discovery.managed.retry")
                }
            }
        }
    }
}

private struct SeerrDiscoverPreviewTitles: View {
    let titles: [SeerrTitle]
    let navigation: SeerrTitleNavigation
    let identifier: String
    var isCurrent: @MainActor () -> Bool = { true }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: CatalogLayout.spacing) {
                ForEach(titles) { title in
                    navigation.titleLink(title, identifier: "\(identifier).\(title.id)", isCurrent: isCurrent)
                        .frame(width: CatalogLayout.gridMinimum * 1.9, alignment: .leading)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
    }
}

private struct SeerrDiscoverShelfPreview: View {
    let shelf: SeerrDiscoverShelf
    let access: SeerrDiscoverShelfAccess
    let watchlist: SeerrWatchlistState
    let accountIsCurrent: @MainActor @Sendable () -> Bool
    let refresh: Int
    var sharedSource: (phase: SeerrDiscoverPreviewPhase, retry: () -> Void)? = nil

    private struct Load: Equatable {
        let access: SeerrDiscoverShelfAccess
        let refresh: Int
        let retry: Int
        let watchlistRevision: Int
    }

    @AppStorage(SeerrDiscoveryPreferences.storageKey) private var contentPreferences = Data()
    @State private var result: (load: Load, titles: [SeerrTitle])?
    @State private var failure: Load?
    @State private var retry = 0

    private var load: Load {
        Load(access: access, refresh: refresh, retry: retry, watchlistRevision: shelf == .watchlist ? watchlist.revision : 0)
    }

    private var navigation: SeerrTitleNavigation {
        SeerrTitleNavigation(client: access.client, user: access.user, watchlist: watchlist)
    }

    private var identifier: String { "seerr.discovery.shelf.\(shelf.rawValue)" }

    var body: some View {
        let request = load
        let local: SeerrDiscoverPreviewPhase = if let result, result.load == request {
            .loaded(result.titles)
        } else if failure == request {
            .failed
        } else {
            .loading
        }
        let phase = sharedSource?.phase ?? local
        let matching = phase.titles
        let source = (matching ?? []).filter { shelf != .watchlist || watchlist.contains($0, fallback: true) }
        let policy = SeerrDiscoveryPreferences(data: contentPreferences).contentPolicy(accountID: access.scope.account.accountID)
        let titles = shelf.preview(source, policy: policy)
        Section {
            if !titles.isEmpty {
                SeerrDiscoverPreviewTitles(titles: titles, navigation: navigation, identifier: identifier)
            } else if case .failed = phase {
                Button("Try Again", systemImage: "arrow.clockwise") {
                    if let sharedSource { sharedSource.retry() }
                    else { retry += 1 }
                }
                    .accessibilityIdentifier("\(identifier).retry")
            } else if matching == nil {
                ProgressView("Loading Titles")
            }
        } header: {
            if matching == nil || !titles.isEmpty {
                HStack {
                    Text(shelf.title)
                        .accessibilityIdentifier("\(identifier).heading")
                    if shelf == .watchlist, !titles.isEmpty {
                        Spacer()
                        NavigationLink("See All") {
                            SeerrWatchlistView(client: access.client, issueUser: access.user, watchlist: watchlist)
                        }
                        .accessibilityLabel("See All in Your Watchlist")
                    }
                }
            }
        }
        .task(id: request) {
            guard sharedSource == nil, result?.load != request, failure != request,
                  access.isCurrent(accountIsCurrent) else { return }
            do {
                let titles = try await shelf.load(using: request.access)
                guard !Task.isCancelled, request.access.isCurrent(accountIsCurrent), request == load else { return }
                result = (request, titles)
            } catch where !Task.isCancelled && request.access.isCurrent(accountIsCurrent) && request == load {
                failure = request
            } catch {}
        }
    }
}

private struct SeerrDiscoverManagedShelfPreview: View {
    let shelf: SeerrManagedShelf
    let access: SeerrDiscoverShelfAccess
    let watchlist: SeerrWatchlistState
    let accountIsCurrent: @MainActor @Sendable () -> Bool
    let refresh: Int

    private struct Load: Equatable {
        let access: SeerrDiscoverShelfAccess
        let shelf: SeerrManagedShelf
        let refresh: Int
        let retry: Int
    }

    @AppStorage(SeerrDiscoveryPreferences.storageKey) private var contentPreferences = Data()
    @State private var result: (load: Load, page: SeerrPage)?
    @State private var failure: Load?
    @State private var retry = 0

    private var load: Load { Load(access: access, shelf: shelf, refresh: refresh, retry: retry) }
    private var identifier: String { "seerr.discovery.managed.\(shelf.id):\(shelf.kind.rawValue)" }
    private var excludesAvailableInDrillIn: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && access.client.server.session.kind == .jellyfin
        #else
        false
        #endif
    }
    private var navigation: SeerrTitleNavigation {
        SeerrTitleNavigation(client: access.client, user: access.user, watchlist: watchlist)
    }

    var body: some View {
        let request = load
        let page = result?.load == request ? result?.page : nil
        let policy = SeerrDiscoveryPreferences(data: contentPreferences).contentPolicy(accountID: access.scope.account.accountID)
        let titles = page.map { SeerrManagedShelf.inlinePreview($0, policy: policy) } ?? []
        Section {
            if !titles.isEmpty {
                SeerrDiscoverPreviewTitles(titles: titles, navigation: navigation, identifier: identifier,
                                           isCurrent: { access.isCurrent(accountIsCurrent) })
            } else if failure == request {
                Button("Try Again", systemImage: "arrow.clockwise") { retry += 1 }
                    .accessibilityIdentifier("\(identifier).retry")
            } else if page == nil {
                ProgressView("Loading Titles")
            }
        } header: {
            if page == nil || !titles.isEmpty {
                HStack {
                    Text(shelf.title)
                        .accessibilityIdentifier("\(identifier).heading")
                    if let page, !titles.isEmpty {
                        Spacer()
                        NavigationLink("See All") {
                            SeerrPagedTitlesView(title: shelf.title, navigation: navigation, moreIdentifier: "seerr.shelf.more",
                                                 initialPage: page, excludesAvailable: excludesAvailableInDrillIn,
                                                 isCurrent: { access.isCurrent(accountIsCurrent) }) { page in
                                .managedShelf(shelf, page: page)
                            }
                        }
                        .accessibilityIdentifier("\(identifier).all")
                    }
                }
            }
        }
        .task(id: request) {
            guard result?.load != request, failure != request, request.access.isCurrent(accountIsCurrent) else { return }
            do {
                let page = try await request.access.client.send(.managedShelf(request.shelf, page: 1), as: SeerrPage.self)
                guard !Task.isCancelled, request.access.isCurrent(accountIsCurrent), request == load else { return }
                result = (request, page)
            } catch where !Task.isCancelled && request.access.isCurrent(accountIsCurrent) && request == load {
                failure = request
            } catch {}
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }
}

private struct SeerrDiscoverCategoryShelfPreview: View {
    let shelf: SeerrDiscoverShelf
    let source: SeerrDiscoverCategorySource
    let access: SeerrDiscoverShelfAccess
    let watchlist: SeerrWatchlistState
    let accountIsCurrent: @MainActor @Sendable () -> Bool
    let refresh: Int

    private struct Load: Equatable {
        let access: SeerrDiscoverShelfAccess
        let refresh: Int
        let retry: Int
    }

    @State private var result: (load: Load, categories: [SeerrDiscoverCategory])?
    @State private var failure: Load?
    @State private var retry = 0

    private var load: Load { Load(access: access, refresh: refresh, retry: retry) }
    private var identifier: String { "seerr.discovery.shelf.\(shelf.rawValue)" }

    var body: some View {
        let request = load
        let categories = result?.load == request ? result?.categories : nil
        Section {
            if let categories, !categories.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: CatalogLayout.spacing) {
                        ForEach(categories) { category in categoryLink(category) }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
            } else if failure == request {
                Button("Try Again", systemImage: "arrow.clockwise") { retry += 1 }
                    .accessibilityIdentifier("\(identifier).retry")
            } else if categories == nil {
                ProgressView()
            }
        } header: {
            if categories?.isEmpty != true {
                Text(shelf.title)
                    .accessibilityIdentifier("\(identifier).heading")
            }
        }
        .task(id: request) {
            guard result?.load != request, failure != request, request.access.isCurrent(accountIsCurrent) else { return }
            do {
                let categories = try await source.load(using: request.access)
                guard !Task.isCancelled, request.access.isCurrent(accountIsCurrent), request == load else { return }
                result = (request, categories)
            } catch where !Task.isCancelled && request.access.isCurrent(accountIsCurrent) && request == load {
                failure = request
            } catch {}
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private func categoryLink(_ category: SeerrDiscoverCategory) -> some View {
        NavigationLink {
            let navigation = SeerrTitleNavigation(client: access.client, user: access.user, watchlist: watchlist)
            SeerrPagedTitlesView(title: category.name, navigation: navigation, kind: category.filter.mediaKind,
                                 moreIdentifier: "seerr.category.more",
                                 isCurrent: { access.isCurrent(accountIsCurrent) }) { page in
                .categoryBrowse(category.filter, page: page)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                AsyncImage(url: category.artwork) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit()
                    } else {
                        Image(systemName: category.filter.symbol)
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: CatalogLayout.gridMinimum * 0.55)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
                Text(category.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
            }
            .frame(width: CatalogLayout.gridMinimum * 1.2, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("\(identifier).\(category.id)")
    }
}

struct SeerrDiscoverShelvesEditor: View {
    let access: SeerrDiscoverShelfAccess
    let accountIsCurrent: @MainActor @Sendable () -> Bool

    @AppStorage(SeerrDiscoverShelfPreferences.storageKey) private var preferenceData = Data()

    private var preferences: SeerrDiscoverShelfPreferences { SeerrDiscoverShelfPreferences(data: preferenceData) }

    var body: some View {
        List {
            if access.isCurrent(accountIsCurrent) {
                let rows = preferences.eligibleRows(for: access)
                Section {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: Binding {
                                preferences.rows(for: access.scope).first { $0.shelf == row.shelf }?.enabled ?? true
                            } set: { enabled in
                                update { $0.setEnabled(enabled, shelf: row.shelf, for: access.scope) }
                            }) {
                                Text(row.shelf.title)
                            }
                            .accessibilityIdentifier("seerr.discovery.shelves.toggle.\(row.shelf.rawValue)")
                            HStack {
                                Button("Move Up", systemImage: "arrow.up") {
                                    guard index > 0 else { return }
                                    update { $0.move(row.shelf, beside: rows[index - 1].shelf, for: access.scope) }
                                }
                                .disabled(index == 0)
                                .accessibilityIdentifier("seerr.discovery.shelves.move-up.\(row.shelf.rawValue)")
                                Button("Move Down", systemImage: "arrow.down") {
                                    guard index + 1 < rows.count else { return }
                                    update { $0.move(row.shelf, beside: rows[index + 1].shelf, for: access.scope) }
                                }
                                .disabled(index + 1 == rows.count)
                                .accessibilityIdentifier("seerr.discovery.shelves.move-down.\(row.shelf.rawValue)")
                            }
                            #if os(iOS)
                            .buttonStyle(.borderless)
                            .labelStyle(.iconOnly)
                            #endif
                        }
                    }
                }
                Section {
                    Button("Reset rows to defaults", systemImage: "arrow.counterclockwise") {
                        update { $0.reset(for: access.scope) }
                    }
                    .accessibilityIdentifier("seerr.discovery.shelves.reset")
                }
            } else {
                ContentUnavailableView("Discovery Unavailable", systemImage: "lock")
            }
        }
        .navigationTitle("Discover Shelves")
    }

    private func update(_ change: (inout SeerrDiscoverShelfPreferences) -> Void) {
        guard access.isCurrent(accountIsCurrent) else { return }
        var updated = preferences
        change(&updated)
        preferenceData = updated.data
    }
}
