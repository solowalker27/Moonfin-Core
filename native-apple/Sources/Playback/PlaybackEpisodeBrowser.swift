import Foundation
import Observation
import SwiftUI

struct PlaybackEpisodeContext: Equatable, Sendable {
    let seriesID: String
    let seriesName: String?
    let seasonID: String?
    let seasonNumber: Int?
    let episodeNumber: Int?

    init?(item: MediaItem) {
        guard item.type == "Episode", let seriesID = item.seriesID, !seriesID.isEmpty else { return nil }
        self.seriesID = seriesID
        seriesName = item.seriesName
        seasonID = [item.seasonContextID, item.seasonID, item.parentID].compactMap { $0 }.first { !$0.isEmpty }
        seasonNumber = item.seasonContextNumber ?? item.parentIndexNumber
        episodeNumber = item.indexNumber
    }
}

#if os(tvOS) || os(iOS)
enum JellyfinEpisodeCast {
    @MainActor
    static func load(
        for episode: PlaybackEpisodeBrowserRequest, episodePeople: [MediaItem.Person]?, using server: MediaServer,
        isCurrent: () -> Bool
    ) async -> [MediaItem.Person]? {
        guard server.session.kind == .jellyfin, server.session == episode.profile,
              !Task.isCancelled, isCurrent() else { return nil }

        let context = episode.context
        let localPeople: [MediaItem.Person]
        if let episodePeople {
            localPeople = episodePeople
        } else {
            // Lightweight Next Up items lack People. Resolve only the active episode.
            let item = try? await server.item(episode.currentID)
            guard !Task.isCancelled, isCurrent() else { return nil }
            if let item, item.id == episode.currentID, item.type == "Episode", item.seriesID == context.seriesID {
                let actualSeason = item.seasonID ?? item.parentID
                let matchesSeason = context.seasonID == nil || actualSeason == context.seasonID || item.parentIndexNumber == 0
                localPeople = matchesSeason ? (item.people ?? []) : []
            } else {
                localPeople = []
            }
        }

        return await load(for: context, episodePeople: localPeople, using: server, isCurrent: isCurrent)
    }

    @MainActor
    static func load(
        for context: PlaybackEpisodeContext, episodePeople: [MediaItem.Person], using server: MediaServer,
        isCurrent: () -> Bool
    ) async -> [MediaItem.Person]? {
        guard !Task.isCancelled, isCurrent() else { return nil }

        var parentActors: [MediaItem.Person] = []
        if let seasonID = context.seasonID, seasonID != context.seriesID {
            let season = try? await server.item(seasonID)
            guard !Task.isCancelled, isCurrent() else { return nil }
            if let season, season.id == seasonID, season.type == "Season",
               (season.seriesID ?? season.parentID) == context.seriesID {
                parentActors = actors(in: season.people ?? [])
            }
        }
        if parentActors.isEmpty {
            let series = try? await server.item(context.seriesID)
            guard !Task.isCancelled, isCurrent() else { return nil }
            if let series, series.id == context.seriesID, series.type == "Series" {
                parentActors = actors(in: series.people ?? [])
            }
        }
        return merge(episodePeople: episodePeople, parentActors: parentActors)
    }

    static func merge(episodePeople: [MediaItem.Person], parentActors: [MediaItem.Person]) -> [MediaItem.Person] {
        let episodeActors = actors(in: episodePeople)
        let episodeActorIDs = Set(episodeActors.map(\.id))
        let inherited = parentActors.filter { !episodeActorIDs.contains($0.id) }
        let episodeCrew = episodePeople.filter { !$0.id.isEmpty && !isActor($0) }
        return episodeActors.map(formatRole) + inherited + episodeCrew.map(formatRole)
    }

    private static func actors(in people: [MediaItem.Person]) -> [MediaItem.Person] {
        people.filter { !$0.id.isEmpty && isActor($0) }
    }

    private static func isActor(_ person: MediaItem.Person) -> Bool {
        person.type == "Actor" || person.type == "GuestStar"
    }

    private static func formatRole(_ person: MediaItem.Person) -> MediaItem.Person {
        let role = person.role?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label: String
        let format: String
        switch person.type {
        case "GuestStar":
            label = String(localized: LocalizedStringResource("Guest Star"))
            format = String(localized: LocalizedStringResource("%@ (Guest Star)"))
            if role.localizedCaseInsensitiveContains(label) { return withRole(role, for: person) }
        case "Director":
            label = String(localized: LocalizedStringResource("Episode Director"))
            format = String(localized: LocalizedStringResource("%@ (Episode Director)"))
            if role.caseInsensitiveCompare("Director") == .orderedSame
                || role.caseInsensitiveCompare(String(localized: LocalizedStringResource("Director"))) == .orderedSame {
                return withRole(label, for: person)
            }
        case "Writer":
            label = String(localized: LocalizedStringResource("Episode Writer"))
            format = String(localized: LocalizedStringResource("%@ (Episode Writer)"))
            if role.caseInsensitiveCompare("Writer") == .orderedSame
                || role.caseInsensitiveCompare(String(localized: LocalizedStringResource("Writer"))) == .orderedSame {
                return withRole(label, for: person)
            }
        default:
            return person
        }
        let formatted = role.isEmpty || role.caseInsensitiveCompare(label) == .orderedSame
            ? label : String(format: format, role)
        return withRole(formatted, for: person)
    }

    private static func withRole(_ role: String, for person: MediaItem.Person) -> MediaItem.Person {
        MediaItem.Person(id: person.id, name: person.name, role: role, type: person.type,
                         primaryImageTag: person.primaryImageTag)
    }
}
#endif

struct PlaybackEpisodeStop {
    enum Requirement {
        case ordinary
        case confirmedJellyfin
        case plexOriginal(PlexEpisodeOriginal)
    }

    enum Result {
        case ordinary(PlaybackEpisodeTrackSelection)
        case jellyfinDirectEpisodeText(PlaybackEpisodeTrackSelection, subtitle: JellyfinDirectEpisodeText,
                                      fallback: PlaybackEpisodeTrackSelection)
        case jellyfinHLSAudio(PlaybackEpisodeTrackIdentity, externalSubRip: PlaybackEpisodeTrackIdentity? = nil,
                              fallback: PlaybackEpisodeTrackSelection)
        case capped(bitrate: Int, tracks: PlaybackEpisodeTrackSelection)
        case cappedSplit(bitrate: Int)
        case directOriginal(primarySubtitleOff: Bool)
        case unconfirmedPlexStop
        case unconfirmedJellyfinStop
        case unconfirmedJellyfinEncoderRelease
    }

    var allowsDownloadedOriginal: @MainActor () -> Bool = { false }
    let perform: @MainActor (Requirement) async -> Result
}

struct PlaybackEpisodeSelection {
    let episodes: [MediaItem]
    let index: Int
}

struct PlaybackEpisodeBrowserRequest {
    let context: PlaybackEpisodeContext
    let currentID: String
    let profile: ServerSession

    init?(playback: PlaybackRequest, session: ServerSession) {
        guard playback.isEpisode, !playback.isAudio, !playback.isLive, playback.localURL == nil,
              playback.cinemaPreroll == nil, let context = playback.episodeContext,
              playback.accountID == session.accountID, playback.serverURL == session.baseURL,
              playback.serverKind == session.kind, playback.userID == session.userID,
              playback.deviceID == session.deviceID, playback.accessToken == session.token,
              playback.authorization == session.authorization, !session.token.isEmpty,
              !playback.itemID.isEmpty else { return nil }
        self.context = context
        currentID = playback.itemID
        profile = session
    }

    func permitsTrackCarry(to playback: PlaybackRequest) -> Bool {
        guard playback.itemID != currentID, playback.trackSelection?.isExplicit != true,
              let next = Self(playback: playback, session: profile) else { return false }
        return next.context.seriesID == context.seriesID
    }

    func cappedPlexFile(for playback: PlaybackRequest, previousBitrate: Int) -> PlexDirectEpisodeFile? {
        guard profile.kind == .plex, previousBitrate > 0, playback.maxStreamingBitrate == previousBitrate,
              permitsTrackCarry(to: playback), let file = playback.plexDirectEpisodeFile,
              playback.mediaSourceID == nil || playback.mediaSourceID == file.sourceID else { return nil }
        return file
    }

    func cappedPlexSplitEpisode(for playback: PlaybackRequest, previousBitrate: Int) -> PlexSplitEpisode? {
        guard profile.kind == .plex, previousBitrate > 0, playback.maxStreamingBitrate == previousBitrate,
              permitsTrackCarry(to: playback), let split = playback.plexSplitEpisode,
              playback.mediaSourceID == nil || playback.mediaSourceID == split.sourceID else { return nil }
        return split
    }

    func directPlexOriginal(for playback: PlaybackRequest) -> PlexEpisodeOriginal? {
        #if os(iOS)
        guard profile.kind == .plex, let authorized = Self(playback: playback, session: profile),
              authorized.context.seriesID == context.seriesID else { return nil }
        return PlexEpisodeOriginal(direct: playback)
        #else
        return nil
        #endif
    }

    func directPlexEpisodeHandoff(from current: PlaybackRequest, to picked: PlaybackRequest)
        -> (previous: PlexEpisodeOriginal, selected: PlexEpisodeOriginal)? {
        guard current.itemID == currentID, picked.itemID != currentID,
              let previous = directPlexOriginal(for: current), let selected = directPlexOriginal(for: picked),
              previous.sourceID != selected.sourceID else { return nil }
        if case .file = previous, case .file = selected { return nil }
        return (previous, selected)
    }

    func seasons(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter { item in
            let series = item.seriesID ?? item.parentID ?? (profile.kind == .plex ? nil : context.seriesID)
            return item.type == "Season" && !item.id.isEmpty && series == context.seriesID
                && seen.insert(item.id).inserted
        }
    }

    func episodes(_ items: [MediaItem], in seasonID: String, seasonNumber: Int? = nil, policy: KidsModePolicy) -> [MediaItem] {
        var seen = Set<String>()
        let visible = items.compactMap { item -> MediaItem? in
            guard !item.id.isEmpty, item.seriesID == context.seriesID, policy.allows(item),
                  !item.isTrailer, EpisodeQueuePlanner.isEligible(item),
                  (item.seasonID ?? item.parentID) == seasonID || (profile.kind != .plex && item.parentIndexNumber == 0),
                  seen.insert(item.id).inserted else { return nil }
            var episode = item
            episode.seasonContextID = seasonID
            episode.seasonContextNumber = seasonNumber
            return episode
        }
        return EpisodeQueuePlanner.ordered(visible)
    }

    func selection(_ confirmed: MediaItem, from episodes: [MediaItem], in seasonID: String,
                   policy: KidsModePolicy) -> PlaybackEpisodeSelection? {
        guard confirmed.id != currentID, let index = episodes.firstIndex(where: { $0.id == confirmed.id }),
              (confirmed.seasonID ?? confirmed.parentID) == (episodes[index].seasonID ?? episodes[index].parentID),
              let refreshed = self.episodes([confirmed], in: seasonID, seasonNumber: episodes[index].seasonContextNumber,
                                           policy: policy).first else { return nil }
        var verified = episodes
        verified[index] = refreshed
        return PlaybackEpisodeSelection(episodes: verified, index: index)
    }
}

@MainActor @Observable
final class PlaybackEpisodeBrowser {
    private(set) var request: PlaybackEpisodeBrowserRequest
    private(set) var seasons: [MediaItem] = []
    private(set) var selectedSeasonID: String?
    private(set) var reportsSeasonFailure = false
    private var rows: [String: [MediaItem]] = [:]
    private var failures = Set<String>()
    @ObservationIgnored private let server: MediaServer
    @ObservationIgnored private let isCurrent: () -> Bool
    @ObservationIgnored private var policy: KidsModePolicy
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var work: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var seasonWork: Task<Void, Never>?

    var episodes: [MediaItem]? { selectedSeasonID.flatMap { rows[$0] } }
    var failed: Bool { selectedSeasonID.map { failures.contains($0) && rows[$0] == nil } ?? reportsSeasonFailure }

    init(request: PlaybackEpisodeBrowserRequest, policy: KidsModePolicy, isCurrent: @escaping () -> Bool) {
        self.request = request
        self.policy = policy
        self.isCurrent = isCurrent
        server = MediaServer(session: request.profile)
    }

    func isFor(_ request: PlaybackEpisodeBrowserRequest) -> Bool {
        request.profile == self.request.profile && request.context.seriesID == self.request.context.seriesID
    }

    func open(_ request: PlaybackEpisodeBrowserRequest, policy: KidsModePolicy) {
        close()
        self.request = request
        if self.policy != policy { rows.removeAll() }
        self.policy = policy
        reportsSeasonFailure = false
        failures.removeAll()
        selectedSeasonID = request.context.seasonID
        if let selectedSeasonID { loadEpisodes(in: selectedSeasonID) }
        let series = request.context.seriesID
        let activeGeneration = generation
        seasonWork = Task { [weak self, server] in
            do {
                let items = try await server.page(.seasons(series)).items
                guard let self, self.accepts(activeGeneration) else { return }
                self.seasons = self.request.seasons(items)
                if let first = self.seasons.first, !self.seasons.contains(where: { $0.id == self.selectedSeasonID }) {
                    self.selectSeason(first.id)
                } else if self.seasons.isEmpty && self.selectedSeasonID == nil {
                    self.reportsSeasonFailure = true
                }
            } catch {
                guard let self, self.accepts(activeGeneration) else { return }
                self.reportsSeasonFailure = true
            }
        }
    }

    func close() {
        generation = UUID()
        seasonWork?.cancel()
        seasonWork = nil
        for task in work.values { task.cancel() }
        work.removeAll()
    }

    func selectSeason(_ id: String) {
        guard id != selectedSeasonID, seasons.contains(where: { $0.id == id }), isCurrent() else { return }
        selectedSeasonID = id
        loadEpisodes(in: id)
    }

    func confirmEpisode(_ id: String) async throws -> PlaybackEpisodeSelection {
        let scopedError = PlaybackFailure("That episode is no longer available.")
        guard isCurrent(), let season = selectedSeasonID, let episodes,
              id != request.currentID, episodes.contains(where: { $0.id == id }) else { throw scopedError }
        let activeGeneration = generation
        let confirmed = try await server.item(id)
        guard accepts(activeGeneration), selectedSeasonID == season else { throw CancellationError() }
        guard confirmed.id == id, let selection = request.selection(confirmed, from: episodes, in: season, policy: policy)
        else { throw scopedError }
        return selection
    }

    private func accepts(_ attempt: UUID) -> Bool {
        attempt == generation && !Task.isCancelled && isCurrent()
    }

    private func loadEpisodes(in season: String) {
        guard work[season] == nil, isCurrent() else { return }
        let attempt = generation
        let series = request.context.seriesID
        work[season] = Task { [weak self, server] in
            do {
                let items = try await server.page(.episodes(seriesID: series, seasonID: season)).items
                guard let self, self.accepts(attempt) else { return }
                let number = self.seasons.first { $0.id == season }?.indexNumber
                    ?? (season == self.request.context.seasonID ? self.request.context.seasonNumber : nil)
                self.rows[season] = self.request.episodes(items, in: season, seasonNumber: number, policy: self.policy)
            } catch {
                guard let self, self.accepts(attempt) else { return }
                self.failures.insert(season)
            }
        }
    }
}

struct PlaybackEpisodeBrowserView: View {
    let browser: PlaybackEpisodeBrowser
    let onDismiss: () -> Void
    let onPick: (PlaybackEpisodeSelection) -> Void

    @State private var selecting: String?
    @State private var selectionError = false
    #if os(tvOS)
    @FocusState private var focusedEpisode: String?
    #endif

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if browser.seasons.count > 1 {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(browser.seasons) { season in
                                Button(seasonTitle(season)) { browser.selectSeason(season.id) }
                                    .buttonStyle(.bordered)
                                    .accessibilityAddTraits(browser.selectedSeasonID == season.id ? .isSelected : [])
                                    .accessibilityIdentifier("playback.episodes.season.\(season.id)")
                            }
                        }
                        .padding(.horizontal)
                    }
                    .disabled(selecting != nil)
                }
                if selectionError {
                    Label("This episode couldn’t be opened.", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                        .accessibilityIdentifier("playback.episodes.selection-error")
                }
                episodeList
            }
            .navigationTitle("Episodes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDismiss)
                }
            }
            .task(id: selecting) {
                guard let selecting else { return }
                do {
                    let choice = try await browser.confirmEpisode(selecting)
                    try Task.checkCancellation()
                    onPick(choice)
                } catch is CancellationError {
                } catch {
                    guard !Task.isCancelled else { return }
                    selectionError = true
                    self.selecting = nil
                }
            }
            #if os(tvOS)
            .defaultFocus($focusedEpisode, browser.request.currentID)
            #endif
        }
    }

    @ViewBuilder private var episodeList: some View {
        if let episodes = browser.episodes, !episodes.isEmpty {
            List(episodes) { episode in
                Button {
                    if episode.id == browser.request.currentID { onDismiss() }
                    else {
                        selectionError = false
                        selecting = episode.id
                    }
                } label: {
                    episodeLabel(episode)
                }
                .disabled(selecting != nil)
                .accessibilityIdentifier("playback.episodes.item.\(episode.id)")
                #if os(tvOS)
                .focused($focusedEpisode, equals: episode.id)
                #endif
            }
        } else if browser.failed {
            ContentUnavailableView("Couldn’t Load Episodes", systemImage: "exclamationmark.circle")
        } else if browser.episodes != nil {
            ContentUnavailableView("No Episodes Available", systemImage: "play.rectangle")
        } else {
            ProgressView("Loading Episodes…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func episodeLabel(_ episode: MediaItem) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(episode.name)
                if let number = episode.indexNumber {
                    Text("Episode \(number)").font(.subheadline).foregroundStyle(.secondary)
                }
                if let overview = episode.overview, !overview.isEmpty {
                    Text(overview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            if selecting == episode.id {
                ProgressView()
            } else if episode.id == browser.request.currentID {
                Image(systemName: "play.circle.fill").accessibilityLabel("Playing")
            }
        }
    }

    private func seasonTitle(_ season: MediaItem) -> String {
        if !season.name.isEmpty { return season.name }
        if let number = season.indexNumber, number > 0 { return String(localized: "Season \(number)") }
        return String(localized: "Specials")
    }
}
