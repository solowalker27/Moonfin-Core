#if os(iOS)
import SwiftUI

struct SiloRequestsLink: View {
    let client: SiloClient
    let profile: SiloClient.ProfileIdentity
    let onSessionError: (any Error) -> Bool

    @State private var showsRequests = false

    var body: some View {
        Button("Requests", systemImage: "tray") { showsRequests = true }
            .accessibilityIdentifier("silo.requests.open")
            .sheet(isPresented: $showsRequests) {
                NavigationStack {
                    SiloRequestsSearch(client: client, profile: profile, onSessionError: onSessionError)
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

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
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
        }
        .task { await checkAccess() }
        .task(id: requested) { if let requested { await search(requested) } }
    }

    private var results: some View {
        List {
            if requested == nil {
                ContentUnavailableView("Search Requests", systemImage: "magnifyingglass")
            }
            ForEach(titles) { title in
                NavigationLink {
                    SiloRequestsDetail(client: client, selected: title, profile: profile,
                                       onSessionError: onSessionError, onAccessLost: loseAccess)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title.title)
                        Text(title.id.kind.label).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("silo.requests.result." + title.id.accessibilityKey)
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
            if allowed { access = true } else { loseAccess() }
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

private struct SiloRequestsDetail: View {
    let client: SiloClient
    let selected: SiloRequestTitle
    let profile: SiloClient.ProfileIdentity
    let onSessionError: (any Error) -> Bool
    let onAccessLost: () -> Void

    @State private var title: SiloRequestTitle?
    @State private var unavailable = false
    @State private var errorMessage: String?
    @State private var attempt = UUID()
    @State private var confirmsMovieRequest = false
    @State private var movieRequest: SiloMovieRequestReceipt?
    @State private var submission: Task<Void, Never>?
    @State private var submissionError: String?
    @State private var checksMovieStatus = false

    var body: some View {
        Group {
            if let title {
                List {
                    LabeledContent("Type") { Text(title.id.kind.label) }
                    if let year = title.year { LabeledContent("Year") { Text(verbatim: String(year)) } }
                    if let status = movieRequest?.status ?? title.requestStatus {
                        LabeledContent("Status") { Text(status.label) }
                            .accessibilityIdentifier("silo.requests.detail.status")
                    }
                    if let overview = title.overview, !overview.isEmpty { Text(overview) }
                    if movieRequest == nil {
                        if checksMovieStatus {
                            Button("Check Request Status", systemImage: "arrow.clockwise") { updateMovieRequest(checkOnly: true) }
                                .disabled(submission != nil)
                        } else if title.canRequestMovie {
                            Button("Request Movie", systemImage: "plus") { confirmsMovieRequest = true }
                                .disabled(submission != nil)
                                .accessibilityIdentifier("silo.requests.movie.submit")
                        }
                    }
                    if submission != nil { ProgressView() }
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
        .navigationTitle(title?.title ?? selected.title)
        .task(id: attempt) { await load() }
        .onDisappear { submission?.cancel() }
        .alert("Request Movie?", isPresented: $confirmsMovieRequest) {
            Button("Cancel", role: .cancel) {}
            Button("Request Movie") { updateMovieRequest(checkOnly: false) }
        } message: {
            Text("Send a request for \(title?.title ?? selected.title)?")
        }
        .alert("Movie Request", isPresented: Binding(
            get: { submissionError != nil }, set: { if !$0 { submissionError = nil } }
        )) {
            Button("OK", role: .cancel) { submissionError = nil }
        } message: {
            Text(submissionError ?? "")
        }
    }

    private func load() async {
        errorMessage = nil
        do {
            let details = try await client.requestTitle(selected.id, forProfile: profile)
            let needsStatus = await client.needsMovieRequestStatusCheck(selected.id, forProfile: profile)
            guard !Task.isCancelled, await client.activeProfile == profile else { return }
            title = details
            checksMovieStatus = needsStatus && details.viewerMovieRequest == nil
        } catch is CancellationError {
            return
        } catch SiloClientError.http(403) {
            guard !Task.isCancelled, await client.activeProfile == profile else { return }
            unavailable = true
            onAccessLost()
        } catch {
            guard !Task.isCancelled, await client.activeProfile == profile, !onSessionError(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func updateMovieRequest(checkOnly: Bool) {
        guard submission == nil, let title, movieRequest == nil,
              checkOnly ? checksMovieStatus : title.canRequestMovie else { return }
        submission = Task {
            defer { submission = nil }
            do {
                let receipt: SiloMovieRequestReceipt
                if checkOnly {
                    let latest = try await client.requestTitle(title.id, forProfile: profile)
                    guard let verified = latest.viewerMovieRequest else { throw SiloMovieRequestError.unconfirmed("") }
                    receipt = verified
                } else {
                    receipt = try await client.submitMovieRequest(title.id, forProfile: profile)
                }
                guard !Task.isCancelled, await client.activeProfile == profile else { return }
                movieRequest = receipt
            } catch is CancellationError {
                return
            } catch {
                let needsStatus = await client.needsMovieRequestStatusCheck(title.id, forProfile: profile)
                let active = await client.activeProfile
                guard !Task.isCancelled else { return }
                if active == nil {
                    _ = onSessionError(error)
                    return
                }
                guard active == profile, !onSessionError(error) else { return }
                checksMovieStatus = needsStatus
                submissionError = error.localizedDescription
            }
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
