import SwiftUI

struct SeerrWatchlistView: View {
    let client: SeerrClient
    let issueUser: SeerrIssueUser?
    let watchlist: SeerrWatchlistState

    @State private var items: [SeerrTitle] = []
    @State private var nextPage: Int?
    @State private var error: String?
    @State private var loading = false
    @State private var started = false
    @State private var moreTask: Task<Void, Never>?
    @State private var requestID: UUID?
    @State private var reloadCount = 0

    var body: some View {
        List {
            ForEach(items.filter { watchlist.contains($0, fallback: true) }) { item in
                NavigationLink {
                    SeerrTitleView(client: client, initial: item, issueUser: issueUser, sharedWatchlist: watchlist)
                } label: {
                    WatchlistRow(client: client, item: item)
                }
                .accessibilityIdentifier("seerr.watchlist.item.\(item.id)")
            }
            if loading {
                ProgressView("Loading Watchlist")
            } else if let error {
                Text(error).foregroundStyle(.secondary)
                Button("Try Again") {
                    if let nextPage, !items.isEmpty { loadMore(page: nextPage) }
                    else { reloadCount += 1 }
                }
            } else if let nextPage {
                Button("Load More") { loadMore(page: nextPage) }
                    .accessibilityIdentifier("seerr.watchlist.more")
            }
        }
        .navigationTitle("Watchlist")
        .overlay {
            if started, items.isEmpty, !loading, error == nil {
                ContentUnavailableView("Watchlist Is Empty", systemImage: "bookmark")
            }
        }
        .task(id: LoadKey(revision: watchlist.revision, reload: reloadCount)) { await refresh() }
        #if os(iOS)
        .refreshable { await refresh() }
        #endif
        .onDisappear { moreTask?.cancel() }
    }

    private struct LoadKey: Equatable {
        let revision: Int
        let reload: Int
    }

    private func refresh() async {
        moreTask?.cancel()
        items = []
        nextPage = nil
        await load(page: 1)
    }

    private func loadMore(page: Int) {
        moreTask?.cancel()
        moreTask = Task { await load(page: page) }
    }

    private func load(page: Int) async {
        let id = UUID()
        requestID = id
        loading = true
        error = nil
        defer {
            if requestID == id {
                loading = false
                started = true
            }
        }
        do {
            let result = try await client.send(.watchlist(page: page), as: SeerrWatchlistPage.self)
            guard !Task.isCancelled, requestID == id else { return }
            let existing = page == 1 ? [] : items
            var seen = Set(existing.map(\.id))
            items = existing + result.items.filter { seen.insert($0.id).inserted }
            nextPage = page < (result.totalPages ?? page) ? page + 1 : nil
        } catch where !Task.isCancelled && requestID == id {
            self.error = error.localizedDescription
        } catch {}
    }
}

private struct WatchlistRow: View {
    let client: SeerrClient
    let item: SeerrTitle

    @State private var details: SeerrTitle?

    var body: some View {
        SeerrTitleRow(item: details ?? item)
            .task(id: item.id) {
                guard details == nil, item.posterPath == nil, let kind = item.kind else { return }
                let title = try? await client.send(.detail(kind: kind, id: item.tmdbID), as: SeerrTitle.self)
                if !Task.isCancelled { details = title }
            }
    }
}

#if os(iOS)
struct JellyfinLocalSeerrWatchlistControl: View {
    let viewer: JellyfinDetailSections.Viewer
    let item: MediaItem
    let authorizationID: UUID?
    let isCurrent: @MainActor () -> Bool

    @State private var visible: Membership?
    @State private var pending: Membership?
    @State private var intent: Intent?

    private struct Scope: Equatable {
        let viewer: JellyfinDetailSections.Viewer
        let itemID: String
        let itemType: String
        let authorizationID: UUID?
    }

    private struct Membership {
        let scope: Scope
        let access: SeerrDiscoverShelfAccess
        let target: JellyfinLocalSeerrIssueIdentity
        let title: SeerrTitle
        let containsTitle: Bool
    }

    private enum Intent: Equatable {
        case change(Bool)
        case verify
    }

    private var scope: Scope {
        Scope(viewer: viewer, itemID: item.id, itemType: item.type, authorizationID: authorizationID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if authorizes(scope) {
                if pending?.scope == scope {
                    Button("Verify Watchlist", systemImage: "arrow.clockwise") { intent = .verify }
                        .accessibilityIdentifier("detail.jellyfin.seerr-watchlist.verify")
                        .disabled(intent != nil)
                } else if let visible, visible.scope == scope {
                    Button {
                        intent = .change(!visible.containsTitle)
                    } label: {
                        if visible.containsTitle {
                            Label("Remove from Watchlist", systemImage: "bookmark.fill")
                        } else {
                            Label("Add to Watchlist", systemImage: "bookmark")
                        }
                    }
                    .accessibilityIdentifier("detail.jellyfin.seerr-watchlist")
                    .disabled(intent != nil)
                }
            }
        }
        .buttonStyle(.bordered)
        .task(id: scope) { await load() }
        .task(id: intent) {
            if let intent { await perform(intent) }
        }
    }

    private func authorizes(_ scope: Scope) -> Bool {
        let account = SeerrAccountScope(session: scope.viewer.session, companion: nil)
        let state = SeerrAccountState.shared
        return scope == self.scope && isCurrent() && !state.blocks(account) &&
            state.authorizationID(for: account) == scope.authorizationID && !Task.isCancelled
    }

    private func load() async {
        let lookup = scope
        guard intent == nil, pending?.scope != lookup else { return }
        pending = nil
        visible = nil
        let membership = await read(lookup, item: item)
        guard authorizes(lookup), intent == nil else { return }
        visible = membership
    }

    private func perform(_ selection: Intent) async {
        defer {
            if intent == selection { intent = nil }
        }
        let lookup = scope
        switch selection {
        case .verify:
            if let pending, pending.scope == lookup { await verify(pending) }
        case .change(let desired):
            guard pending == nil, let visible, visible.scope == lookup else { return }
            guard let before = await refreshed(visible), authorizes(lookup) else {
                if authorizes(lookup) { self.visible = nil }
                return
            }
            guard before.containsTitle != desired else {
                self.visible = before
                return
            }

            let client = before.access.client
            let target = before.target
            let endpoint: SeerrClient.Endpoint = desired
                ? .addWatchlist(kind: target.kind, id: target.tmdbID, title: before.title.name)
                : .removeWatchlist(kind: target.kind, id: target.tmdbID)
            pending = before
            // A lost response can follow an accepted write. The retry reads membership.
            _ = try? await client.send(endpoint)
            await verify(before)
        }
    }

    private func verify(_ expected: Membership) async {
        guard let confirmed = await refreshed(expected), authorizes(expected.scope) else { return }
        visible = confirmed
        pending = nil
    }

    private func refreshed(_ expected: Membership) async -> Membership? {
        guard authorizes(expected.scope),
              let latest = try? await expected.access.client.server.item(expected.target.itemID),
              authorizes(expected.scope),
              let confirmed = await read(expected.scope, item: latest),
              confirmed.target == expected.target, confirmed.access.scope == expected.access.scope,
              authorizes(expected.scope) else { return nil }
        return confirmed
    }

    private func read(_ lookup: Scope, item: MediaItem) async -> Membership? {
        guard authorizes(lookup), item.id == lookup.itemID, item.type == lookup.itemType else { return nil }
        if ["Movie", "Series"].contains(item.type), JellyfinLocalSeerrIssueIdentity(item: item) == nil { return nil }

        let server = MediaServer(session: lookup.viewer.session)
        let client = SeerrClient(server: server)
        func current() -> Bool { authorizes(lookup) }
        guard let user = try? await client.confirmedJellyfinSeerrUser(isCurrent: current),
              let access = SeerrDiscoverShelfAccess(client: client, user: user, revision: lookup.authorizationID),
              current(),
              let target = try? await JellyfinLocalSeerrIssueIdentity.resolve(item, server: server, isCurrent: current),
              current(),
              let detail = try? await client.send(.detail(kind: target.kind, id: target.tmdbID), as: SeerrTitleDetails.self),
              current(), detail.title.kind == target.kind, detail.title.tmdbID == target.tmdbID,
              let membership = detail.title.onUserWatchlist else { return nil }

        if let linkedID = detail.title.mediaInfo?.jellyfinMediaId, !linkedID.isEmpty, linkedID != target.libraryTitleID {
            return nil
        }
        return Membership(scope: lookup, access: access, target: target, title: detail.title, containsTitle: membership)
    }
}
#endif
