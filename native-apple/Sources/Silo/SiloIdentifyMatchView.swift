import SwiftUI

struct SiloIdentifyMatchView: View {
    let client: SiloIdentifyMatchClient
    let isCurrent: ServerAdministrationClient.CurrentScope
    let onVerifiedReplacement: (SiloTitle, SiloClient.ProfileIdentity) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var target: SiloTitle?
    @State private var loadingTarget = true
    @State private var targetRevision = 0
    @State private var query = SiloIdentifyQuery()
    @State private var results: (query: SiloIdentifyQuery, listing: SiloIdentifyMatchClient.Listing)?
    @State private var selection: SiloIdentifyCandidate?
    @State private var operation: Task<Void, Never>?
    @State private var failure: String?
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            Form {
                if isCurrent() {
                    if let target {
                        searchFields(for: target)
                        if let results, results.query == query {
                            matches(results.listing)
                        }
                    } else if loadingTarget {
                        ProgressView("Loading Title…")
                    } else {
                        Button("Retry") { targetRevision += 1 }
                    }
                }
            }
            .navigationTitle("Identify Match")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(operation != nil)
                }
            }
            .alert("Apply Match?", isPresented: Binding(
                get: { selection != nil },
                set: { if !$0 { selection = nil } }
            ), presenting: selection) { candidate in
                Button("Apply Match", role: .destructive) { apply(candidate) }
                Button("Cancel", role: .cancel) { selection = nil }
            } message: { candidate in
                Text("Use the provider metadata for “\(candidate.title)” on this title?\n\n\(candidate.displayProviderIDs)")
            }
            .alert("Couldn’t Identify Title", isPresented: Binding(
                get: { failure != nil },
                set: { if !$0 { failure = nil } }
            )) {
                Button("OK", role: .cancel) { failure = nil }
            } message: { Text(failure ?? "") }
            .alert("Match Applied", isPresented: Binding(
                get: { notice != nil },
                set: { if !$0 { notice = nil } }
            )) {
                Button("Done") { dismiss() }
            } message: { Text(notice ?? "") }
            .task(id: targetRevision) { await prepare() }
        }
        .interactiveDismissDisabled(operation != nil)
        .onDisappear { operation?.cancel() }
    }

    private func searchFields(for target: SiloTitle) -> some View {
        Section {
            TextField("Title", text: $query.title)
                .accessibilityIdentifier("silo.identify.title")
            TextField("Release Year", text: $query.year)
                .accessibilityIdentifier("silo.identify.year")
            #if os(tvOS)
            providerIDFields
            #else
            DisclosureGroup("Provider IDs") { providerIDFields }
            #endif
            Button("Search", systemImage: "magnifyingglass") { search() }
                .accessibilityIdentifier("silo.identify.search")
            if operation != nil { ProgressView() }
        } header: {
            Text(target.title)
        }
        .disabled(operation != nil)
    }

    private var providerIDFields: some View {
        Group {
            TextField("TheMovieDb ID", text: $query.tmdbID)
            TextField("IMDb ID", text: $query.imdbID)
            TextField("TheTVDB ID", text: $query.tvdbID)
        }
    }

    private func matches(_ listing: SiloIdentifyMatchClient.Listing) -> some View {
        Section("Matches") {
            if listing.candidates.isEmpty {
                Text("No Matches Found").foregroundStyle(.secondary)
            } else {
                ForEach(listing.candidates) { candidate in
                    Button { selection = candidate } label: {
                        SiloIdentifyCandidateRow(client: client, candidate: candidate, isCurrent: isCurrent)
                    }
                    .accessibilityIdentifier("silo.identify.candidate")
                }
            }
            if listing.truncated {
                Text("Refine the search to narrow the results.").foregroundStyle(.secondary)
            }
        }
        .disabled(operation != nil)
    }

    private func prepare() async {
        guard isCurrent() else { return }
        loadingTarget = true
        defer { loadingTarget = false }
        do {
            let title = try await client.target(isCurrent: isCurrent)
            guard isCurrent(), !Task.isCancelled else { return }
            target = title
            query = SiloIdentifyQuery(title: title.title, year: title.year.map { String($0) } ?? "")
        } catch {
            present(error)
        }
    }

    private func search() {
        guard operation == nil, isCurrent(), let target else { return }
        let submitted = query
        results = nil
        operation = Task {
            defer { operation = nil }
            do {
                let listing = try await client.search(submitted, target: target, isCurrent: isCurrent)
                guard isCurrent(), !Task.isCancelled else { return }
                results = (submitted, listing)
            } catch {
                present(error)
            }
        }
    }

    private func apply(_ candidate: SiloIdentifyCandidate) {
        guard operation == nil, isCurrent(), let target, let results,
              results.query == query, results.listing.candidates.contains(where: { $0.id == candidate.id }) else { return }
        operation = Task {
            defer { operation = nil }
            do {
                let result = try await client.apply(candidate, from: results.query, target: target, isCurrent: isCurrent)
                guard isCurrent(), !Task.isCancelled else { return }
                switch result {
                case .adopt(let verified):
                    dismiss()
                    onVerifiedReplacement(verified, client.profile)
                case .updatedSeries:
                    notice = "Silo applied the match to the series."
                case .unverified:
                    notice = "Moonfin couldn’t verify the updated title. The original title remains open."
                }
            } catch {
                present(error)
            }
        }
    }

    private func present(_ error: any Error) {
        guard !(error is CancellationError), isCurrent(), !Task.isCancelled else { return }
        failure = error.localizedDescription
    }
}

private struct SiloIdentifyCandidateRow: View {
    let client: SiloIdentifyMatchClient
    let candidate: SiloIdentifyCandidate
    let isCurrent: ServerAdministrationClient.CurrentScope
    @State private var preview: CGImage?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let preview {
                Image(preview, scale: 1, label: Text("Provider Artwork"))
                    .resizable().scaledToFit().frame(width: 56, height: 80)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(candidate.title).font(.headline)
                let metadata = [candidate.year.map { String($0) }, candidate.displaySources.isEmpty ? nil : candidate.displaySources.joined(separator: ", ")]
                    .compactMap { $0 }.joined(separator: " · ")
                if !metadata.isEmpty { Text(metadata).font(.subheadline).foregroundStyle(.secondary) }
                if let summary = candidate.overview, !summary.isEmpty {
                    Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            }
        }
        .task(id: candidate.imageURL) {
            preview = nil
            guard candidate.imageURL != nil, let image = try? await client.preview(candidate, isCurrent: isCurrent),
                  !Task.isCancelled, isCurrent() else { return }
            preview = image
        }
    }
}
