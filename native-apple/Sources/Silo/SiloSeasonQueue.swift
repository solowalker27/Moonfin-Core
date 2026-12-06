import Foundation

struct SiloEpisodeIdentity: Equatable, Sendable {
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

    var seriesID: String { "series-" + seriesKey }
    var seasonID: String { "season-\(seriesKey)-\(season)" }

    func matches(_ title: SiloTitle) -> Bool {
        title.kind == .episode && Self(title.id) == self &&
            (title.seriesID ?? seriesID) == seriesID &&
            (title.seasonNumber ?? season) == season &&
            (title.episodeNumber ?? episode) == episode
    }
}

extension SiloClient {
    func nextSeasonEpisode(after current: SiloTitle, forProfile profile: ProfileIdentity) async throws -> SiloTitle? {
        guard activeProfile == profile else { throw CancellationError() }
        try Task.checkCancellation()
        guard let identity = SiloEpisodeIdentity(current.id), identity.matches(current) else { return nil }

        let cards = try await seasonEpisodes(id: identity.seasonID, forProfile: profile)
        guard cards.contains(where: { $0.id == current.id && identity.matches($0) }) else { return nil }

        var seen = Set<String>()
        let following = cards.compactMap { card -> (SiloTitle, SiloEpisodeIdentity)? in
            guard let candidate = SiloEpisodeIdentity(card.id), candidate.seasonID == identity.seasonID,
                  candidate.episode > identity.episode, seen.insert(card.id).inserted else { return nil }
            return (card, candidate)
        }.sorted { $0.1.episode < $1.1.episode }
        guard let (next, nextIdentity) = following.first, nextIdentity.matches(next),
              following.dropFirst().first?.1.episode != nextIdentity.episode else { return nil }
        let hydrated = try await authorizedSeriesEpisode(next.id, seriesID: identity.seriesID, forProfile: profile)
        guard nextIdentity.matches(hydrated) else { throw SiloClientError.invalidResponse }
        return try await playbackVersions(hydrated, forProfile: profile).isEmpty ? nil : hydrated
    }
}
