import Foundation

extension SiloClient {
    func seriesNextEpisode(_ series: SiloTitle, forProfile profile: ProfileIdentity) async throws -> SiloTitle? {
        guard activeProfile == profile else { throw CancellationError() }
        try Task.checkCancellation()
        guard series.kind == .series, !series.isPlayed, let advertisedID = series.playContentID else { return nil }
        guard Self.siloSeriesID(forEpisode: advertisedID) == series.id else { throw SiloClientError.invalidResponse }
        let episode = try await authorizedSeriesEpisode(advertisedID, seriesID: series.id, forProfile: profile)
        guard !episode.isPlayed else { return nil }
        return episode
    }

    func seriesBeginningEpisode(_ series: SiloTitle, forProfile profile: ProfileIdentity) async throws -> SiloTitle? {
        guard activeProfile == profile else { throw CancellationError() }
        try Task.checkCancellation()
        guard series.kind == .series else { return nil }
        let seasons = try await children(of: series, forProfile: profile)
            .filter { $0.kind == .season && Self.siloSeriesID(forSeason: $0.id) == series.id && ($0.seriesID ?? series.id) == series.id }
            .sorted { Self.seasonOrder($0) < Self.seasonOrder($1) }
        var visitedSeasons = Set<String>()
        var visitedEpisodes = Set<String>()
        for season in seasons where visitedSeasons.insert(season.id).inserted {
            let cards = try await children(of: season, forProfile: profile)
                .filter {
                    $0.kind == .episode && Self.siloSeriesID(forEpisode: $0.id) == series.id && ($0.seriesID ?? series.id) == series.id &&
                        ($0.seasonNumber == nil || season.seasonNumber == nil || $0.seasonNumber == season.seasonNumber)
                }
                .sorted { ($0.episodeNumber ?? Int.max) < ($1.episodeNumber ?? Int.max) }
            for candidate in cards where visitedEpisodes.insert(candidate.id).inserted {
                do {
                    let episode = try await authorizedSeriesEpisode(candidate.id, seriesID: series.id, forProfile: profile)
                    if !(try await playbackVersions(episode, forProfile: profile)).isEmpty { return episode }
                } catch SiloClientError.http(404) {
                    continue
                }
            }
        }
        return nil
    }

    func authorizedSeriesEpisode(_ id: String, seriesID: String, fresh: Bool = false, forProfile profile: ProfileIdentity) async throws -> SiloTitle {
        let episode = try await detail(id: id, fresh: fresh, forProfile: profile)
        guard episode.id == id, episode.kind == .episode, (episode.seriesID ?? seriesID) == seriesID else {
            throw SiloClientError.invalidResponse
        }
        return episode
    }

    private static func siloSeriesID(forSeason seasonID: String) -> String? {
        guard seasonID.hasPrefix("season-") else { return nil }
        let remaining = seasonID.dropFirst("season-".count)
        guard let separator = remaining.lastIndex(of: "-") else { return nil }
        let series = remaining[..<separator]
        let number = remaining[remaining.index(after: separator)...]
        guard !series.isEmpty, !number.isEmpty, number.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return "series-" + series
    }

    private static func seasonOrder(_ season: SiloTitle) -> Int {
        let number = season.seasonNumber ?? season.id.split(separator: "-").last.flatMap { Int($0) }
        // Regular seasons lead an explicit series restart when specials also exist.
        return number == 0 ? Int.max : number ?? (Int.max - 1)
    }
}
