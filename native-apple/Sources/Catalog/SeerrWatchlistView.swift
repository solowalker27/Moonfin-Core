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
