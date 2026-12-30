import SwiftUI

struct SeerrRequestsView: View {
    let client: SeerrClient
    let initialUser: SeerrIssueUser?
    let watchlist: SeerrWatchlistState
    var isCurrent: @MainActor () -> Bool = { true }

    @State private var user: SeerrIssueUser?
    @State private var filter = SeerrRequestFilter.all
    @State private var sort = SeerrRequestSort.newest
    @State private var results = SeerrRequestResults()
    @State private var titles: [String: SeerrTitle] = [:]
    @State private var requestID: UUID?
    @State private var loadError: String?
    @State private var failedOffset = 0
    @State private var needsRefresh = false
    @State private var revision = 0
    @State private var loadedSelection: Selection?
    @State private var arrAvailable = false
    @State private var arrQueues: [SeerrArrTarget: SeerrArrQueue] = [:]

    private var arrClient: SeerrArrQueueClient { client.arrQueueClient }

    private var showsViewerCaption: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && client.server.session.kind == .jellyfin && user?.canManageRequests == false
        #else
        false
        #endif
    }

    private var supportsSort: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && client.server.session.kind == .jellyfin
        #elseif os(tvOS)
        client.server.session.kind == .jellyfin
        #else
        false
        #endif
    }

    private var canLoad: Bool { !supportsSort || isCurrent() }

    private struct Query: Equatable {
        let userID: Int
        let requester: Int?
        let filter: SeerrRequestFilter
        let sort: SeerrRequestSort
    }

    private struct Selection: Equatable {
        let query: Query
        let revision: Int
    }

    private var selection: Selection? {
        guard canLoad, let user else { return nil }
        return .init(query: .init(userID: user.id, requester: user.requestOwnerScope, filter: filter, sort: sort),
                     revision: revision)
    }

    var body: some View {
        if canLoad {
            requests
        } else {
            ContentUnavailableView("Discovery Unavailable", systemImage: "lock")
                .navigationTitle("Requests")
        }
    }

    private var requests: some View {
        List {
            if let user, let selection {
                Section {
                    Menu {
                        Picker("Request Status", selection: $filter) {
                            ForEach(SeerrRequestFilter.allCases) { filter in Text(filter.title).tag(filter) }
                        }
                    } label: {
                        LabeledContent("Status", value: filter.title)
                    }
                    .accessibilityIdentifier("seerr.requests.filter")

                    if supportsSort {
                        sortControl
                            .accessibilityIdentifier("seerr.requests.sort")
                    }
                }

                Section {
                    ForEach(loadedSelection?.query == selection.query ? results.entries : []) { entry in
                        NavigationLink {
                            SeerrRequestDetailView(client: client, user: user, initial: entry,
                                                   title: title(for: entry), watchlist: watchlist) {
                                needsRefresh = true
                            }
                        } label: {
                            requestRow(entry)
                        }
                        .accessibilityIdentifier("seerr.requests.row.\(entry.id)")
                        .task(id: entry.titleKey) { await loadTitle(for: entry) }
                        .task(id: arrAvailable ? entry.arrQueueTarget : nil) { await loadArrQueue(for: entry) }
                    }
                    if loadedSelection == selection, let nextOffset = results.nextOffset, requestID == nil, loadError == nil {
                        Button("Load More Requests") {
                            Task { await load(selection, offset: nextOffset) }
                        }
                        .accessibilityIdentifier("seerr.requests.more")
                    }
                }
            }

            if requestID != nil || (user == nil && loadError == nil) {
                ProgressView("Loading Requests")
            } else if let loadError {
                Text(loadError).foregroundStyle(.secondary)
                Button("Try Again") {
                    Task {
                        if user == nil { await loadUser() }
                        else if let selection { await load(selection, offset: failedOffset) }
                    }
                }
            } else if loadedSelection != nil && results.entries.isEmpty {
                ContentUnavailableView("No Requests", systemImage: "list.bullet")
            }
        }
        .navigationTitle("Requests")
        .task { if user == nil { await loadUser() } }
        .task {
            let available = await arrClient.isAvailable()
            guard !Task.isCancelled else { return }
            arrAvailable = available
            if !available { arrQueues = [:] }
        }
        .task(id: selection) {
            guard let selection, loadedSelection != selection else { return }
            if loadedSelection?.query != selection.query {
                loadedSelection = nil
                results = SeerrRequestResults()
            }
            await load(selection, offset: 0)
        }
        .onAppear {
            guard needsRefresh else { return }
            needsRefresh = false
            revision += 1
        }
        .refreshable {
            if let selection { await load(selection, offset: 0) }
        }
    }

    private var sortControl: some View {
        let label = LabeledContent("Sort By") { Text(sort.title) }
        #if os(tvOS)
        return Button {
            sort = sort == .newest ? .lastModified : .newest
        } label: {
            label
        }
        #else
        return Menu {
            Picker("Sort By", selection: $sort) {
                ForEach(SeerrRequestSort.allCases) { choice in Text(choice.title).tag(choice) }
            }
        } label: {
            label
        }
        #endif
    }

    private func requestRow(_ entry: SeerrRequestEntry) -> some View {
        let title = title(for: entry)
        let queue = entry.arrQueueTarget.flatMap { arrQueues[$0] }?.scoped(to: entry.seasonNumbers)
        let progress = queue?.inArr == true ? queue?.progress : entry.downloadProgress
        return HStack(spacing: 12) {
            if let url = title?.posterURL {
                AsyncImage(url: url) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Image(systemName: entry.type == .tv ? "tv" : "film")
                }
                .frame(width: 40, height: 60)
                .clipShape(.rect(cornerRadius: 6))
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title?.name ?? entry.displayTitle)
                    .font(.headline)
                Label(entry.displayStatus.title, systemImage: entry.displayStatus.symbol)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let requester = entry.requestedBy?.displayTitle {
                    Group {
                        if showsViewerCaption {
                            ViewThatFits(in: .horizontal) {
                                Text("Requested by \(requester)")
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Requested by")
                                    Text(requester).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        } else {
                            Text(requester)
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                if showsViewerCaption, let date = entry.date {
                    Text(date, format: .dateTime.year().month(.abbreviated).day())
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let progress {
                    SeerrDownloadProgressView(progress: progress, quality: entry.quality)
                } else if let wait = queue?.wait {
                    SeerrArrWaitView(wait: wait)
                }
            }
            if entry.is4k == true {
                Spacer(minLength: 4)
                Text("4K")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func title(for entry: SeerrRequestEntry) -> SeerrTitle? {
        entry.titleKey.flatMap { titles[$0] }
    }

    private func loadTitle(for entry: SeerrRequestEntry) async {
        guard let key = entry.titleKey, let id = entry.media?.tmdbId, titles[key] == nil else { return }
        if let title = try? await client.send(.detail(kind: entry.type, id: id), as: SeerrTitle.self),
           !Task.isCancelled {
            titles[key] = title
        }
    }

    private func loadArrQueue(for entry: SeerrRequestEntry) async {
        guard arrAvailable, let target = entry.arrQueueTarget else { return }
        let queue = await arrClient.queue(for: target)
        if !Task.isCancelled, arrAvailable { arrQueues[target] = queue }
    }

    private func loadUser() async {
        loadError = nil
        guard canLoad else { return }
        do {
            let identity: SeerrIssueUser
            if let initialUser {
                identity = initialUser
            } else {
                identity = try await client.send(.issueUser, as: SeerrIssueUser.self)
            }
            guard !Task.isCancelled, canLoad else { return }
            filter = identity.initialRequestFilter
            user = identity
        } catch where !Task.isCancelled && canLoad {
            loadError = error.localizedDescription
        } catch {}
    }

    private func load(_ requested: Selection, offset: Int) async {
        guard selection == requested, offset == 0 || loadedSelection == requested else { return }
        let id = UUID()
        requestID = id
        loadError = nil
        defer { if requestID == id { requestID = nil } }
        do {
            let endpoint = SeerrClient.Endpoint.managedRequests(offset: offset, filter: requested.query.filter,
                                                                requestedBy: requested.query.requester, sort: requested.query.sort)
            let page = try await client.send(endpoint, as: SeerrRequestPage.self)
            guard !Task.isCancelled, requestID == id, selection == requested else { return }
            if offset == 0 {
                results.replace(with: page)
                loadedSelection = requested
            } else {
                results.append(page, offset: offset)
            }
        } catch where !Task.isCancelled && requestID == id && selection == requested {
            loadError = error.localizedDescription
            failedOffset = offset
        } catch {}
    }
}

private struct SeerrRequestDetailView: View {
    let client: SeerrClient
    let user: SeerrIssueUser
    let title: SeerrTitle?
    let watchlist: SeerrWatchlistState
    let didUpdate: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var entry: SeerrRequestEntry
    @State private var proposedAction: SeerrRequestAction?
    @State private var waiting = false
    @State private var refreshNeeded = false
    @State private var message: String?
    @State private var arrQueue = SeerrArrQueueState()

    private var arrClient: SeerrArrQueueClient { client.arrQueueClient }
    private var arrScope: SeerrArrQueueState.Scope {
        SeerrArrQueueState.Scope(target: entry.arrQueueTarget, seasons: entry.seasonNumbers)
    }

    init(client: SeerrClient, user: SeerrIssueUser, initial: SeerrRequestEntry,
         title: SeerrTitle?, watchlist: SeerrWatchlistState, didUpdate: @escaping () -> Void) {
        self.client = client
        self.user = user
        self.title = title
        self.watchlist = watchlist
        self.didUpdate = didUpdate
        _entry = State(initialValue: initial)
    }

    private var titleText: String { title?.name ?? entry.displayTitle }
    private var presentingAction: Binding<Bool> {
        Binding(get: { proposedAction != nil }, set: { if !$0 { proposedAction = nil } })
    }

    var body: some View {
        Form {
            Section {
                if let title {
                    NavigationLink {
                        SeerrTitleView(client: client, initial: title, issueUser: user, sharedWatchlist: watchlist)
                    } label: {
                        SeerrTitleRow(item: title)
                    }
                    .accessibilityIdentifier("seerr.requests.title")
                } else {
                    Text(titleText).font(.headline)
                }
            }

            Section {
                LabeledContent("Status", value: entry.displayStatus.title)
                LabeledContent("Quality", value: entry.qualityTitle)
                if let requester = entry.requestedBy?.displayTitle {
                    LabeledContent("Requested By", value: requester)
                }
                if let date = entry.date {
                    LabeledContent("Requested At") {
                        Text(date, format: .dateTime.year().month().day())
                    }
                }
                if !entry.seasonNumbers.isEmpty {
                    LabeledContent("Seasons", value: entry.seasonNumbers.map(String.init).joined(separator: ", "))
                }
            }

            if arrQueue.hasStatus(fallback: entry.downloadProgress) {
                Section("Download") {
                    SeerrArrDownloadRows(tracker: arrQueue, fallback: entry.downloadProgress, quality: entry.quality,
                                         client: arrClient)
                }
            }

            if refreshNeeded {
                Section {
                    Button("Reload Request", systemImage: "arrow.clockwise") {
                        Task { await refreshRequest() }
                    }
                    .disabled(waiting)
                }
            } else if !entry.actions(for: user).isEmpty {
                Section {
                    ForEach(entry.actions(for: user)) { action in
                        Button(role: action.isDestructive ? .destructive : nil) {
                            proposedAction = action
                        } label: {
                            Label(action.title, systemImage: action.symbol)
                        }
                        .accessibilityIdentifier("seerr.requests.action.\(action.rawValue)")
                    }
                    .disabled(waiting)
                }
            }

            if waiting { ProgressView() }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
        .navigationTitle("Request Details")
        .task(id: entry.tracksDownloads) { await trackDownload() }
        .task(id: arrScope) { await arrQueue.track(arrScope, using: arrClient) }
        .alert(proposedAction?.title ?? "Confirm Request Action", isPresented: presentingAction,
               presenting: proposedAction) { action in
            Button(action == .cancel ? "Keep Request" : "Go Back", role: .cancel) {}
            Button(action.title, role: action.isDestructive ? .destructive : nil) {
                Task { await perform(action) }
            }
        } message: { _ in
            Text(titleText)
        }
    }

    private func trackDownload() async {
        while !Task.isCancelled, entry.tracksDownloads {
            guard (try? await Task.sleep(for: SeerrDownloadProgress.refreshInterval)) != nil else { return }
            guard !waiting, !refreshNeeded else { continue }
            let current = try? await client.send(.requestDetails(id: entry.id), as: SeerrRequestEntry.self)
            if let current, !Task.isCancelled, !waiting, !refreshNeeded { entry = current }
        }
    }

    private func perform(_ action: SeerrRequestAction) async {
        guard !waiting, !refreshNeeded, entry.actions(for: user).contains(action) else { return }
        waiting = true
        message = nil
        defer { waiting = false }
        do {
            _ = try await client.send(.requestAction(id: entry.id, action: action))
            didUpdate()
            if action == .cancel {
                dismiss()
                return
            }
            await updateEntry()
        } catch {
            message = error.localizedDescription
        }
    }

    private func refreshRequest() async {
        guard !waiting else { return }
        waiting = true
        defer { waiting = false }
        await updateEntry()
    }

    private func updateEntry() async {
        do {
            entry = try await client.send(.requestDetails(id: entry.id), as: SeerrRequestEntry.self)
            refreshNeeded = false
            message = nil
        } catch {
            refreshNeeded = true
            message = "The request was updated. Reload it to see its current status."
        }
    }
}
