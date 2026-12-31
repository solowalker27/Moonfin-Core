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
    let submitted: (SeerrRequestSelection) -> Void

    struct ScopedAuthority {
        let isCurrent: @MainActor () -> Bool
        let prepare: @MainActor () async throws -> Void
    }

    @Environment(\.dismiss) private var dismiss
    @State private var quota: SeerrRequestQuota?
    @State private var checkingQuota = true
    @State private var allSeasons = true
    @State private var selected: Set<Int> = []
    @State private var sending = false
    @State private var error: String?

    private var policy: SeerrRequestPolicy {
        var policy = initialPolicy
        policy.quota = quota
        return policy
    }

    private var isCurrent: Bool { scopedAuthority?.isCurrent() ?? true }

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
                    Button("Send Request") {
                        Task { await submit() }
                    }
                    .disabled(!isCurrent || checkingQuota || sending || (try? validated.get()) == nil)
                    .accessibilityIdentifier("seerr.request.send")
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
        guard isCurrent else { return }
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
            try await client.submitRequest(kind: kind, id: initialPolicy.title.tmdbID, quality: quality, selection: selection)
            try Task.checkCancellation()
            guard isCurrent else { return }
            submitted(selection)
            dismiss()
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
            if error as? SeerrRequestCreationError == .quotaExceeded { await loadQuota() }
        } catch {}
    }
}
