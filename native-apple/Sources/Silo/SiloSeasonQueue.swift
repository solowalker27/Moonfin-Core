import Foundation

struct SiloSeasonScope: Equatable, Sendable {
    let seriesKey: String
    let season: Int

    init(seriesKey: String, season: Int) {
        self.seriesKey = seriesKey
        self.season = season
    }

    init?(_ title: SiloTitle) {
        guard title.kind == .season, title.id.hasPrefix("season-"),
              let separator = title.id.lastIndex(of: "-"),
              separator > title.id.index(title.id.startIndex, offsetBy: "season-".count),
              let number = Int(title.id[title.id.index(after: separator)...]), number >= 0 else { return nil }
        let seriesKey = String(title.id[..<separator].dropFirst("season-".count))
        self.init(seriesKey: seriesKey, season: number)
        guard id == title.id, (title.seasonNumber ?? number) == number,
              (title.seriesID ?? seriesID) == seriesID else { return nil }
    }

    var id: String { "season-\(seriesKey)-\(season)" }
    var seriesID: String { "series-" + seriesKey }

    func contains(_ episode: SiloEpisodeIdentity) -> Bool {
        episode.seriesKey == seriesKey && (episode.season == season || episode.season == 0)
    }
}

struct SiloEpisodeIdentity: Hashable, Sendable {
    let seriesKey: String
    let season: Int
    let episode: Int

    init?(_ id: String) {
        let parts = id.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count >= 4, parts.first == "episode",
              parts.suffix(2).allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let season = Int(parts[parts.count - 2]), let last = parts.last, let episode = Int(last) else { return nil }
        let key = parts.dropFirst().dropLast(2).joined(separator: "-")
        guard !key.isEmpty else { return nil }
        self.seriesKey = key
        self.season = season
        self.episode = episode
    }

    var scope: SiloSeasonScope { .init(seriesKey: seriesKey, season: season) }
    var seriesID: String { scope.seriesID }

    func matches(_ title: SiloTitle) -> Bool {
        title.kind == .episode && Self(title.id) == self &&
            (title.seriesID ?? seriesID) == seriesID &&
            (title.seasonNumber ?? season) == season &&
            (title.episodeNumber ?? episode) == episode
    }
}

struct SiloQueuedEpisode: Sendable {
    let title: SiloTitle
    let scope: SiloSeasonScope
}

enum SiloSeasonPlaybackMode: Equatable, Sendable {
    case play, resume, replay

    static func forSeason(_ episodes: [SiloTitle], scope: SiloSeasonScope) -> Self? {
        SiloSeasonQueue(episodes, scope: scope).primaryEpisode?.mode
    }
}

struct SiloSeasonPlaybackSelection: Sendable {
    let episode: SiloQueuedEpisode
    let mode: SiloSeasonPlaybackMode

    var startSeconds: Double { mode == .resume ? episode.title.positionSeconds ?? 0 : 0 }
}

private extension SiloTitle {
    var hasAiredForPlayback: Bool {
        catalogPremiereDate.map { $0 <= Date().addingTimeInterval(5 * 60) } ?? true
    }
}

private struct SiloSeasonQueue {
    struct Episode {
        let title: SiloTitle
        let identity: SiloEpisodeIdentity
    }

    let scope: SiloSeasonScope
    let episodes: [Episode]
    private let identityCounts: [SiloEpisodeIdentity: Int]

    init(_ cards: [SiloTitle], scope: SiloSeasonScope) {
        self.scope = scope
        var seen = Set<String>()
        let scoped = cards.compactMap { card -> Episode? in
            guard let identity = SiloEpisodeIdentity(card.id), scope.contains(identity),
                  seen.insert(card.id).inserted else { return nil }
            return Episode(title: card, identity: identity)
        }
        // A special is only inline if the authorized season actually includes regular episodes.
        let regular = scoped.filter { $0.identity.season == scope.season }
        if scope.season > 0, !regular.isEmpty, scoped.count > regular.count {
            episodes = scoped
        } else {
            episodes = regular.sorted { $0.identity.episode < $1.identity.episode }
        }
        identityCounts = Dictionary(episodes.map { ($0.identity, 1) }, uniquingKeysWith: +)
    }

    var primaryEpisode: (episode: Episode, mode: SiloSeasonPlaybackMode)? {
        let candidates = episodes.filter { validated($0) && $0.title.hasAiredForPlayback }
        guard let first = candidates.first else { return nil }
        guard let unwatched = candidates.first(where: { !$0.title.isPlayed }) else { return (first, .replay) }
        let started = candidates.contains { $0.title.isPlayed || ($0.title.positionSeconds ?? 0) > 0 }
        return (unwatched, started ? .resume : .play)
    }

    var browserEpisodes: [Episode] {
        episodes.filter { validated($0) && $0.title.hasAiredForPlayback && $0.title.versions?.isEmpty != true }
    }

    func validated(_ episode: Episode) -> Bool {
        episode.identity.matches(episode.title) && identityCounts[episode.identity] == 1
    }
}

extension SiloClient {
    func seasonPrimaryPlayback(in scope: SiloSeasonScope, forProfile profile: ProfileIdentity) async throws -> SiloSeasonPlaybackSelection? {
        let seasons = try await seriesSeasons(id: scope.seriesID, fresh: true, forProfile: profile)
        let canonical = seasons.filter { $0.id == scope.id }
        guard canonical.count == 1, canonical.first.flatMap(SiloSeasonScope.init) == scope else { return nil }
        let queue = try await playbackQueue(in: scope, fresh: true, forProfile: profile)
        guard let choice = queue.primaryEpisode,
              let episode = try await playableQueueEpisode(choice.episode, in: queue, fresh: true, forProfile: profile),
              episode.title.isPlayed == (choice.mode == .replay) else { return nil }
        return SiloSeasonPlaybackSelection(episode: episode, mode: choice.mode)
    }

    func nextPlaybackEpisode(after current: SiloTitle, in seasonContext: SiloSeasonScope? = nil, fresh: Bool = false,
                             includesSpecials: Bool = true, forProfile profile: ProfileIdentity) async throws -> SiloQueuedEpisode? {
        guard activeProfile == profile else { throw CancellationError() }
        try Task.checkCancellation()
        guard let identity = SiloEpisodeIdentity(current.id), identity.matches(current) else { return nil }
        let scope = seasonContext ?? identity.scope
        guard scope.contains(identity) else { return nil }

        let season = try await playbackQueue(in: scope, fresh: fresh, forProfile: profile)
        let episodes = includesSpecials ? season.episodes : regularEpisodes(in: season)
        guard let currentIndex = episodes.firstIndex(where: { $0.title.id == current.id }),
              season.validated(episodes[currentIndex]) else { return nil }

        if let next = episodes.dropFirst(currentIndex + 1).first {
            return try await playableQueueEpisode(next, in: season, fresh: fresh, forProfile: profile)
        }

        let seasons = try await seriesSeasons(id: scope.seriesID, fresh: fresh, forProfile: profile)
        guard let successor = seasons.compactMap(SiloSeasonScope.init)
            .filter({ $0.seriesKey == scope.seriesKey && $0.season > scope.season })
            .min(by: { $0.season < $1.season }) else { return nil }

        let nextSeason = try await playbackQueue(in: successor, fresh: fresh, forProfile: profile)
        let nextEpisodes = includesSpecials ? nextSeason.episodes : regularEpisodes(in: nextSeason)
        guard let first = nextEpisodes.first(where: { $0.title.hasAiredForPlayback }) else { return nil }
        return try await playableQueueEpisode(first, in: nextSeason, fresh: fresh, forProfile: profile)
    }

    private func regularEpisodes(in queue: SiloSeasonQueue) -> [SiloSeasonQueue.Episode] {
        queue.episodes.filter { $0.identity.season == queue.scope.season && $0.identity.season > 0 }
            .sorted { $0.identity.episode < $1.identity.episode }
    }

    func episodeBrowserSeasons(for request: SiloEpisodeBrowserRequest) async throws -> [SiloEpisodeBrowserSeason] {
        let cards = try await seriesSeasons(id: request.scope.seriesID, forProfile: request.profile)
        var seen = Set<String>()
        return cards.compactMap { card in
            guard let scope = SiloSeasonScope(card), scope.seriesKey == request.scope.seriesKey,
                  seen.insert(scope.id).inserted else { return nil }
            return SiloEpisodeBrowserSeason(scope: scope, title: card.title)
        }
    }

    func episodeBrowserEpisodes(in scope: SiloSeasonScope, for request: SiloEpisodeBrowserRequest) async throws -> [SiloTitle] {
        guard scope.seriesKey == request.scope.seriesKey else { return [] }
        return try await playbackQueue(in: scope, forProfile: request.profile).browserEpisodes.map(\.title)
    }

    func episodeBrowserSelection(_ id: String, in scope: SiloSeasonScope,
                                 for request: SiloEpisodeBrowserRequest) async throws -> SiloQueuedEpisode? {
        guard id != request.currentID, scope.seriesKey == request.scope.seriesKey,
              let identity = SiloEpisodeIdentity(id), scope.contains(identity) else { return nil }
        let queue = try await playbackQueue(in: scope, forProfile: request.profile)
        guard let choice = queue.browserEpisodes.first(where: { $0.title.id == id }) else { return nil }
        return try await playableQueueEpisode(choice, in: queue, forProfile: request.profile)
    }

    private func playbackQueue(in scope: SiloSeasonScope, fresh: Bool = false, forProfile profile: ProfileIdentity) async throws -> SiloSeasonQueue {
        let cards = try await seasonEpisodes(id: scope.id, fresh: fresh, forProfile: profile)
        return SiloSeasonQueue(cards, scope: scope)
    }

    private func playableQueueEpisode(_ episode: SiloSeasonQueue.Episode, in queue: SiloSeasonQueue,
                                      fresh: Bool = false, forProfile profile: ProfileIdentity) async throws -> SiloQueuedEpisode? {
        guard queue.validated(episode), episode.title.hasAiredForPlayback else { return nil }
        let hydrated = try await authorizedSeriesEpisode(episode.title.id, seriesID: queue.scope.seriesID,
                                                        fresh: fresh, forProfile: profile)
        guard episode.identity.matches(hydrated) else { throw SiloClientError.invalidResponse }
        guard hydrated.hasAiredForPlayback, !(try await playbackVersions(hydrated, fresh: fresh, forProfile: profile)).isEmpty else { return nil }
        return SiloQueuedEpisode(title: hydrated, scope: queue.scope)
    }
}
