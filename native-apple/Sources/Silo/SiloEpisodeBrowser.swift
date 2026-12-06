import SwiftUI

struct SiloEpisodeBrowserRequest: Equatable, Sendable {
    let currentID: String
    let scope: SiloSeasonScope
    let profile: SiloClient.ProfileIdentity

    init?(current: SiloTitle, seasonContext: SiloSeasonScope?, profile: SiloClient.ProfileIdentity) {
        guard let identity = SiloEpisodeIdentity(current.id), identity.matches(current) else { return nil }
        let scope = seasonContext ?? identity.scope
        guard scope.contains(identity) else { return nil }
        self.currentID = current.id
        self.scope = scope
        self.profile = profile
    }
}

struct SiloEpisodeBrowserSeason: Identifiable, Sendable {
    let scope: SiloSeasonScope
    let title: String
    var id: String { scope.id }
}

struct SiloEpisodeBrowserView: View {
    let client: SiloClient
    let request: SiloEpisodeBrowserRequest
    let onSessionError: (any Error) -> Bool
    let choose: (SiloQueuedEpisode) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var season: SiloSeasonScope
    @State private var seasons: [SiloEpisodeBrowserSeason] = []
    @State private var episodes: [SiloTitle]?
    @State private var readError: String?
    @State private var selectionError: String?
    @State private var selecting: String?

    init(client: SiloClient, request: SiloEpisodeBrowserRequest, onSessionError: @escaping (any Error) -> Bool,
         choose: @escaping (SiloQueuedEpisode) -> Void) {
        self.client = client
        self.request = request
        self.onSessionError = onSessionError
        self.choose = choose
        _season = State(initialValue: request.scope)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if seasons.count > 1 {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(seasons) { option in
                                Button(option.title) {
                                    guard option.scope != season else { return }
                                    episodes = nil
                                    readError = nil
                                    selectionError = nil
                                    season = option.scope
                                }
                                .buttonStyle(.bordered)
                                .accessibilityAddTraits(option.scope == season ? .isSelected : [])
                                .accessibilityIdentifier("silo.episodes.\(option.id)")
                            }
                        }
                        .padding(.horizontal)
                    }
                    .disabled(selecting != nil)
                }
                if let selectionError {
                    Label(selectionError, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                        .accessibilityIdentifier("silo.episodes.selection-error")
                }
                episodeList
            }
            .navigationTitle("Episodes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await loadSeasons() }
            .task(id: season) { await loadEpisodes(in: season) }
            .task(id: selecting) {
                if let selecting { await selectEpisode(selecting, in: season) }
            }
        }
    }

    @ViewBuilder
    private var episodeList: some View {
        if let episodes, !episodes.isEmpty {
            List(episodes) { entry in
                Button {
                    if entry.id == request.currentID {
                        dismiss()
                    } else {
                        selectionError = nil
                        selecting = entry.id
                    }
                } label: {
                    HStack {
                        if let image = client.artworkURL(entry.poster) {
                            SiloArtwork(url: image, symbol: "play.rectangle", aspect: 16 / 9)
                                .frame(width: 100)
                                .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading) {
                            Text(entry.title)
                            if let number = SiloEpisodeIdentity(entry.id)?.episode {
                                Text("Episode \(number)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if selecting == entry.id {
                            ProgressView()
                        } else if entry.id == request.currentID {
                            Image(systemName: "play.circle.fill")
                                .accessibilityLabel("Playing")
                        }
                    }
                }
                .disabled(selecting != nil)
                .accessibilityIdentifier("silo.episodes.\(entry.id)")
            }
        } else if let readError {
            ContentUnavailableView("Couldn’t Load Episodes", systemImage: "exclamationmark.circle",
                                   description: Text(readError))
        } else if episodes != nil {
            ContentUnavailableView("No Episodes Available", systemImage: "play.rectangle")
        } else {
            ProgressView("Loading Episodes…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func loadSeasons() async {
        do {
            let options = try await client.episodeBrowserSeasons(for: request)
            try Task.checkCancellation()
            seasons = options
            if let first = options.first, !options.contains(where: { $0.scope == season }) {
                episodes = nil
                readError = nil
                season = first.scope
            }
        } catch {
            if !Task.isCancelled, !(error is CancellationError), onSessionError(error) { dismiss() }
        }
    }

    private func loadEpisodes(in scope: SiloSeasonScope) async {
        do {
            let result = try await client.episodeBrowserEpisodes(in: scope, for: request)
            try Task.checkCancellation()
            guard season == scope else { return }
            episodes = result
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), season == scope else { return }
            if onSessionError(error) { dismiss() }
            else { readError = error.localizedDescription }
        }
    }

    private func selectEpisode(_ id: String, in scope: SiloSeasonScope) async {
        defer { if !Task.isCancelled, selecting == id { selecting = nil } }
        do {
            guard let pick = try await client.episodeBrowserSelection(id, in: scope, for: request) else {
                throw SiloClientError.playbackUnavailable
            }
            try Task.checkCancellation()
            guard season == scope, selecting == id else { return }
            choose(pick)
            dismiss()
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), selecting == id else { return }
            if onSessionError(error) { dismiss() }
            else { selectionError = error.localizedDescription }
        }
    }
}
