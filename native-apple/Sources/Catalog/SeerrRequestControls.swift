import SwiftUI

struct SeerrRequestControls: View {
    let policy: SeerrRequestPolicy
    let requestSent: Bool
    let pendingCancellations: [SeerrOwnedPendingRequest]
    let isCancelling: Bool
    let select: (SeerrRequestQuality) -> Void
    let cancel: (SeerrOwnedPendingRequest) -> Void

    @State private var proposedCancellation: SeerrOwnedPendingRequest?

    var body: some View {
        let qualities = SeerrRequestQuality.allCases.filter(policy.canRequest)
        if !qualities.isEmpty || requestSent || !pendingCancellations.isEmpty {
            Section("Request") {
                ForEach(qualities) { quality in
                    Button(buttonTitle(for: quality), systemImage: "plus.circle") { select(quality) }
                        .accessibilityIdentifier("seerr.request.\(quality.rawValue)")
                }
                if requestSent {
                    Label("Request Sent", systemImage: "checkmark.circle")
                        .accessibilityIdentifier("seerr.request.sent")
                }
                ForEach(pendingCancellations) { request in
                    Button(role: .destructive) { proposedCancellation = request } label: {
                        Label {
                            VStack(alignment: .leading) {
                                Text(request.actionTitle)
                                if !request.seasons.isEmpty {
                                    HStack(spacing: 4) {
                                        Text("Seasons")
                                        Text(request.seasons.sorted().map(String.init).joined(separator: ", "))
                                    }
                                    .font(.caption)
                                }
                            }
                        } icon: {
                            Image(systemName: "xmark.circle")
                        }
                    }
                    .accessibilityIdentifier("seerr.title.cancel-request.\(request.id)")
                }
            }
            .disabled(isCancelling)
            .alert(Text(proposedCancellation?.actionTitle ?? LocalizedStringResource("Cancel Request")),
                   isPresented: Binding(get: { proposedCancellation != nil }, set: { if !$0 { proposedCancellation = nil } }),
                   presenting: proposedCancellation) { request in
                Button("Keep Request", role: .cancel) {}
                Button(role: .destructive) { cancel(request) } label: { Text(request.actionTitle) }
            } message: { _ in
                Text(policy.title.name)
            }
        }
    }

    private func buttonTitle(for quality: SeerrRequestQuality) -> String {
        switch (policy.title.kind, quality) {
        case (.tv?, .hd): "Request Series"
        case (.tv?, .ultraHD): "Request 4K Series"
        case (_, .hd): "Request Movie"
        case (_, .ultraHD): "Request 4K Movie"
        }
    }
}

struct SeerrRequestForm: View {
    let client: SeerrClient
    let kind: SeerrKind
    let quality: SeerrRequestQuality
    let initialPolicy: SeerrRequestPolicy
    var scopedAuthority: ScopedAuthority? = nil
    var verifiedSubmission: VerifiedSubmission? = nil
    let submitted: (SeerrRequestSelection) -> Void

    struct ScopedAuthority {
        let isCurrent: @MainActor () -> Bool
        let prepare: @MainActor () async throws -> Void
    }

    struct VerifiedSubmission {
        let isCurrent: @MainActor () -> Bool
        let hasPending: @MainActor () -> Bool
        let send: @MainActor (SeerrRequestSelection) async throws -> SeerrRequestSelection
        let verify: @MainActor () async throws -> SeerrRequestSelection
    }

    @Environment(\.dismiss) private var dismiss
    @State private var quota: SeerrRequestQuota?
    @State private var checkingQuota = true
    @State private var allSeasons = true
    @State private var selected: Set<Int> = []
    @State private var sending = false
    @State private var needsVerifiedReadback = false
    @State private var error: String?

    private var policy: SeerrRequestPolicy {
        var policy = initialPolicy
        policy.quota = quota
        return policy
    }

    private var isCurrent: Bool { scopedAuthority?.isCurrent() ?? verifiedSubmission?.isCurrent() ?? true }
    private var hasPending: Bool { needsVerifiedReadback || verifiedSubmission?.hasPending() == true }

    private var validated: Result<SeerrRequestSelection, Error> {
        Result { try policy.selection(quality, seasonNumbers: allSeasons ? nil : selected) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Title", value: initialPolicy.title.name)
                    LabeledContent("Quality", value: quality.title)
                }
                if kind == .tv {
                    Section("Seasons") {
                        Toggle("All Eligible Seasons", isOn: $allSeasons)
                            .accessibilityIdentifier("seerr.request.all")
                        if !allSeasons {
                            ForEach(policy.eligibleSeasonNumbers(for: quality), id: \.self) { season in
                                Toggle(seasonName(season), isOn: seasonSelected(season))
                                    .accessibilityIdentifier("seerr.request.season.\(season)")
                            }
                        }
                    }
                    .disabled(hasPending)
                }
                if checkingQuota {
                    ProgressView("Checking Quota")
                } else if let remaining = policy.remainingQuota {
                    LabeledContent("Remaining Quota") {
                        if kind == .tv {
                            Text(remaining == 1 ? "1 season" : "\(remaining) seasons")
                        } else {
                            Text(remaining == 1 ? "1 movie" : "\(remaining) movies")
                        }
                    }
                }
                if case .failure(let failure) = validated, failure as? SeerrRequestCreationError == .quotaExceeded {
                    Text(failure.localizedDescription).foregroundStyle(.secondary)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Request \(quality.title)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if hasPending, let verifiedSubmission {
                        Button("Verify Request") {
                            Task { await verify(verifiedSubmission) }
                        }
                        .disabled(!isCurrent || sending)
                        .accessibilityIdentifier("seerr.request.verify")
                    } else {
                        Button("Send Request") {
                            Task { await submit() }
                        }
                        .disabled(!isCurrent || checkingQuota || sending || (try? validated.get()) == nil)
                        .accessibilityIdentifier("seerr.request.send")
                    }
                }
            }
            .task { await loadQuota() }
        }
        .interactiveDismissDisabled(sending)
    }

    private func seasonName(_ number: Int) -> String {
        initialPolicy.title.seasons?.first { $0.seasonNumber == number }?.name ?? "Season \(number)"
    }

    private func seasonSelected(_ number: Int) -> Binding<Bool> {
        Binding(get: { selected.contains(number) }, set: { isSelected in
            if isSelected { selected.insert(number) } else { selected.remove(number) }
        })
    }

    private func loadQuota() async {
        guard isCurrent, !hasPending else {
            checkingQuota = false
            return
        }
        if let user = initialPolicy.user {
            let result = try? await client.send(.quota(userID: user.id), as: SeerrRequestQuota.self)
            if !Task.isCancelled, isCurrent { quota = result }
        }
        if !Task.isCancelled, isCurrent { checkingQuota = false }
    }

    private func submit() async {
        guard isCurrent, !checkingQuota, !sending, let selection = try? validated.get() else { return }
        sending = true
        error = nil
        defer { sending = false }
        do {
            if let scopedAuthority {
                try await scopedAuthority.prepare()
                try Task.checkCancellation()
                guard isCurrent else { return }
            }
            let completed: SeerrRequestSelection
            if let verifiedSubmission {
                completed = try await verifiedSubmission.send(selection)
            } else {
                try await client.submitRequest(kind: kind, id: initialPolicy.title.tmdbID, quality: quality, selection: selection)
                completed = selection
            }
            try Task.checkCancellation()
            guard isCurrent else { return }
            submitted(completed)
            dismiss()
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
            needsVerifiedReadback = verifiedSubmission?.hasPending() == true
            if error as? SeerrRequestCreationError == .quotaExceeded { await loadQuota() }
        } catch {}
    }

    private func verify(_ submission: VerifiedSubmission) async {
        guard isCurrent, !sending, submission.hasPending() else { return }
        sending = true
        error = nil
        defer { sending = false }
        do {
            let selection = try await submission.verify()
            try Task.checkCancellation()
            guard isCurrent else { return }
            submitted(selection)
            dismiss()
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
        } catch {}
    }
}

#if os(iOS)
struct JellyfinLocalSeriesRequestControl: View {
    let access: JellyfinLocalSeriesRequestAccess

    @AppStorage(JellyfinPendingSeriesRequest.storageKey) private var pendingData = Data()
    @State private var snapshot: JellyfinLocalSeriesRequestAccess.Snapshot?
    @State private var sheet: Sheet?
    @State private var sentOwner: JellyfinPendingSeriesRequest.Owner?

    private struct Scope: Equatable {
        let viewer: JellyfinDetailSections.Viewer
        let seriesID: String
        let authorizationID: UUID?
    }

    private struct Sheet: Identifiable {
        let id = UUID()
        let snapshot: JellyfinLocalSeriesRequestAccess.Snapshot
        let quality: SeerrRequestQuality
    }

    private var scope: Scope {
        .init(viewer: access.viewer, seriesID: access.item.id, authorizationID: access.authorizationID)
    }

    private var pendingRequests: [JellyfinPendingSeriesRequest] {
        (try? JSONDecoder().decode([JellyfinPendingSeriesRequest].self, from: pendingData)) ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if access.allowsRequests, let snapshot {
                if let pending = pending(for: snapshot.owner) {
                    Button("Verify Request", systemImage: "arrow.clockwise") {
                        sheet = .init(snapshot: snapshot, quality: pending.quality)
                    }
                    .accessibilityIdentifier("detail.jellyfin.series-request.verify")
                } else {
                    ForEach(SeerrRequestQuality.allCases.filter(snapshot.policy.canRequest)) { quality in
                        Button {
                            sheet = .init(snapshot: snapshot, quality: quality)
                        } label: {
                            if quality == .hd {
                                Label("Request More", systemImage: "plus.circle")
                            } else {
                                Label("Request More in 4K", systemImage: "plus.circle")
                            }
                        }
                        .accessibilityIdentifier("detail.jellyfin.series-request.\(quality.rawValue)")
                    }
                }
                if sentOwner == snapshot.owner {
                    Label("Request Sent", systemImage: "checkmark.circle")
                        .accessibilityIdentifier("detail.jellyfin.series-request.sent")
                }
            }
        }
        .buttonStyle(.bordered)
        .task(id: scope) {
            let opening = scope
            snapshot = nil
            let value = try? await access.load()
            if access.allowsRequests, scope == opening { snapshot = value }
        }
        .sheet(item: $sheet) { selection in
            let client = SeerrClient(server: MediaServer(session: access.viewer.session))
            SeerrRequestForm(client: client, kind: .tv, quality: selection.quality,
                             initialPolicy: selection.snapshot.policy, verifiedSubmission: verifiedSubmission(for: selection)) { _ in }
        }
    }

    private func verifiedSubmission(for selection: Sheet) -> SeerrRequestForm.VerifiedSubmission {
        let owner = selection.snapshot.owner
        return .init(isCurrent: { access.allowsRequests }, hasPending: { pending(for: owner) != nil }, send: { choice in
            guard access.allowsRequests, pending(for: owner) == nil else {
                throw JellyfinLocalSeriesRequestAccess.ReceiptUnconfirmed()
            }
            let prepared = try await access.prepare(choice, quality: selection.quality, basedOn: selection.snapshot)
            guard access.allowsRequests, pending(for: owner) == nil else { throw CancellationError() }
            save(prepared, for: owner)
            do {
                try await access.submit(prepared)
            } catch let refusal as SeerrRequestCreationError where refusal != .seasonUnavailable {
                if access.allowsRequests { save(nil, for: owner) }
                throw refusal
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Seerr may already have accepted the request. Read back without submitting again.
            }
            return try await verify(prepared)
        }, verify: {
            guard let saved = pending(for: owner) else { throw JellyfinLocalSeriesRequestAccess.ReceiptUnconfirmed() }
            return try await verify(saved)
        })
    }

    private func verify(_ pending: JellyfinPendingSeriesRequest) async throws -> SeerrRequestSelection {
        do {
            let accepted = try await access.verify(pending)
            guard access.allowsRequests, self.pending(for: pending.owner) == pending else { throw CancellationError() }
            save(nil, for: pending.owner)
            snapshot = accepted
            sentOwner = accepted.owner
            return .seasons(pending.seasons)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw JellyfinLocalSeriesRequestAccess.ReceiptUnconfirmed()
        }
    }

    private func pending(for owner: JellyfinPendingSeriesRequest.Owner) -> JellyfinPendingSeriesRequest? {
        pendingRequests.first { $0.owner == owner }
    }

    private func save(_ request: JellyfinPendingSeriesRequest?, for owner: JellyfinPendingSeriesRequest.Owner) {
        var values = pendingRequests.filter { $0.owner != owner }
        if let request { values.append(request) }
        if let data = try? JSONEncoder().encode(values) { pendingData = data }
    }
}
#endif
