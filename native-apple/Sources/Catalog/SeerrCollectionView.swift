import SwiftUI

struct SeerrCollectionView: View {
    let client: SeerrClient
    let reference: SeerrCollectionReference
    let initialUser: SeerrIssueUser?
    let watchlist: SeerrWatchlistState

    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var collection: SeerrCollection?
    @State private var user: SeerrIssueUser?
    @State private var settings: SeerrPublicSettings?
    @State private var quota: SeerrRequestQuota?
    @State private var loading = true
    @State private var error: String?
    @State private var showingRequest = false
    @State private var result: SeerrCollectionSubmission?
    @State private var submitted: [SeerrRequestQuality: Set<Int>] = [:]

    private var policy: SeerrCollectionRequestPolicy? {
        collection.map { SeerrCollectionRequestPolicy(collection: $0, user: user, settings: settings,
                                                      quota: quota, submitted: submitted) }
    }

    var body: some View {
        Group {
            if !kidsModePolicy.allows(.requests) {
                ContentUnavailableView("Collection Unavailable", systemImage: "lock")
            } else if let collection {
                Form {
                    Section {
                        header(collection)
                        if let policy, !policy.availableQualities.isEmpty {
                            Button("Request Collection", systemImage: "plus.circle") { showingRequest = true }
                                .disabled(loading)
                                .accessibilityIdentifier("seerr.collection.request")
                        }
                        if let result {
                            Label(result.allAccepted ? "\(result.accepted.count) Requests Accepted"
                                  : "\(result.accepted.count) of \(result.total) Requests Accepted",
                                  systemImage: result.allAccepted ? "checkmark.circle" : "exclamationmark.circle")
                            if let message = result.firstFailure { Text(message).foregroundStyle(.secondary) }
                        }
                        if let error { Text(error).foregroundStyle(.secondary) }
                    }

                    Section("Movies") {
                        ForEach(collection.visibleParts) { part in
                            NavigationLink {
                                SeerrTitleView(client: client, initial: part, issueUser: user, sharedWatchlist: watchlist)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    SeerrTitleRow(item: part)
                                    if let status = ultraHDStatus(for: part), !status.isEmpty {
                                        Text(status).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .accessibilityIdentifier("seerr.collection.movie.\(part.tmdbID)")
                        }
                        if collection.visibleParts.isEmpty {
                            ContentUnavailableView("No Movies", systemImage: "film")
                        }
                    }
                }
                .refreshable { await load() }
            } else if loading {
                ProgressView("Loading Collection")
            } else {
                ContentUnavailableView {
                    Label("Collection Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error ?? "The collection could not be loaded.")
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            }
        }
        .navigationTitle(collection?.name ?? reference.title)
        .task(id: kidsModePolicy.allows(.requests)) { await load() }
        .sheet(isPresented: $showingRequest) {
            if let policy, kidsModePolicy.allows(.requests) {
                SeerrCollectionRequestForm(client: client, policy: policy) { quality, outcome in
                    submitted[quality, default: []].formUnion(outcome.accepted)
                    result = outcome
                    Task { await load() }
                }
            }
        }
    }

    private func header(_ collection: SeerrCollection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let name = collection.name ?? reference.title
            HStack(spacing: 12) {
                if let poster = collection.posterURL ?? reference.posterURL {
                    AsyncImage(url: poster) { image in
                        image.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: {
                        Image(systemName: "film.stack")
                    }
                    .frame(width: 52, height: 78)
                    .clipShape(.rect(cornerRadius: 6))
                    .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.headline)
                    Text("\(collection.availableCount) of \(collection.visibleParts.count) Movies in Library")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if let overview = collection.overview, !overview.isEmpty { Text(overview) }
        }
    }

    private func ultraHDStatus(for part: SeerrTitle) -> String? {
        if submitted[.ultraHD]?.contains(part.tmdbID) == true { return "4K Requested" }
        switch part.mediaInfo?.status4k {
        case 2: return "4K Requested"
        case 3: return "4K Processing"
        case 4: return "4K Partially Available"
        case 5: return "4K Available"
        default: return nil
        }
    }

    private func load() async {
        guard kidsModePolicy.allows(.requests) else { return }
        loading = true
        error = nil
        defer { loading = false }
        async let fetched = client.send(.collection(id: reference.id), as: SeerrCollection.self)
        async let account = currentAccount()
        async let publicSettings = try? client.send(.publicSettings, as: SeerrPublicSettings.self)
        do {
            let (collection, user, settings) = try await (fetched, account, publicSettings)
            let quota = if let user {
                try? await client.send(.quota(userID: user.id), as: SeerrRequestQuota.self)
            } else {
                nil as SeerrRequestQuota?
            }
            guard !Task.isCancelled else { return }
            self.collection = collection
            self.user = user
            self.settings = settings
            self.quota = quota
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
        } catch {}
    }

    private func currentAccount() async -> SeerrIssueUser? {
        if let initialUser { return initialUser }
        return try? await client.send(.issueUser, as: SeerrIssueUser.self)
    }
}

private struct SeerrCollectionRequestForm: View {
    let client: SeerrClient
    let policy: SeerrCollectionRequestPolicy
    let completed: (SeerrRequestQuality, SeerrCollectionSubmission) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var quality: SeerrRequestQuality
    @State private var selected: Set<Int>
    @State private var sending = false
    @State private var current = 0
    @State private var error: String?

    init(client: SeerrClient, policy: SeerrCollectionRequestPolicy,
         completed: @escaping (SeerrRequestQuality, SeerrCollectionSubmission) -> Void) {
        self.client = client
        self.policy = policy
        self.completed = completed
        let first = policy.availableQualities.first ?? .hd
        _quality = State(initialValue: first)
        _selected = State(initialValue: policy.defaultSelection(for: first))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if policy.availableQualities.count > 1 {
                        Picker("Quality", selection: $quality) {
                            ForEach(policy.availableQualities) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("seerr.collection.quality")
                    } else {
                        LabeledContent("Quality", value: quality.title)
                    }
                    if let remaining = policy.remainingQuota {
                        LabeledContent("Remaining Quota", value: remaining == 1 ? "1 movie" : "\(remaining) movies")
                    }
                }

                Section("Movies") {
                    let defaults = policy.defaultSelection(for: quality)
                    let eligible = Set(policy.eligibleParts(for: quality).map(\.tmdbID))
                    if !defaults.isEmpty {
                        Toggle("Select All Eligible Movies", isOn: Binding(
                            get: { selected == defaults },
                            set: { selected = $0 ? defaults : [] }
                        ))
                    }
                    ForEach(policy.collection.visibleParts) { part in
                        let id = part.tmdbID
                        Toggle(part.name, isOn: Binding(
                            get: { selected.contains(id) },
                            set: { value in
                                if value { selected.insert(id) } else { selected.remove(id) }
                            }
                        ))
                        .disabled(!eligible.contains(id) || (!selected.contains(id) && selected.count >= defaults.count))
                        .accessibilityIdentifier("seerr.collection.part.\(id)")
                    }
                }

                if sending { ProgressView("Requesting \(current) of \(selected.count)") }
                if let error { Text(error).foregroundStyle(.secondary) }
            }
            .disabled(sending)
            .navigationTitle("Request Collection")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }.disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send Requests") { Task { await submit() } }
                        .disabled(sending || (try? policy.selection(quality, selected: selected)) == nil)
                        .accessibilityIdentifier("seerr.collection.send")
                }
            }
            .onChange(of: quality) { _, newValue in
                selected = policy.defaultSelection(for: newValue)
                error = nil
            }
        }
        .interactiveDismissDisabled(sending)
    }

    private func submit() async {
        guard !sending else { return }
        sending = true
        error = nil
        defer { sending = false }
        do {
            async let fetched = client.send(.collection(id: policy.collection.id), as: SeerrCollection.self)
            async let account = client.send(.issueUser, as: SeerrIssueUser.self)
            async let settings = try? client.send(.publicSettings, as: SeerrPublicSettings.self)
            let (collection, user, routing) = try await (fetched, account, settings)
            guard user.id == policy.user?.id else { throw SeerrRequestCreationError.permission }
            let quota = try? await client.send(.quota(userID: user.id), as: SeerrRequestQuota.self)
            let fresh = SeerrCollectionRequestPolicy(collection: collection, user: user, settings: routing,
                                                     quota: quota ?? policy.quota, submitted: policy.submitted)
            let ids = try fresh.selection(quality, selected: selected)
            let flavor = quality
            let outcome = await SeerrCollectionSubmission.run(ids, progress: { current = $0 }) { id in
                try await client.submitRequest(kind: .movie, id: id, quality: flavor, selection: .movie)
            }
            completed(flavor, outcome)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
