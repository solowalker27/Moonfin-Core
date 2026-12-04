import Foundation

struct NativeMediaBarReleaseBadge: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case newSeries, newSeason, newEpisodes
    }

    let kind: Kind
    let season: Int
    var episode: Int? = nil

    var title: String {
        switch kind {
        case .newSeries: String(localized: "New Series")
        case .newSeason: String(localized: "New Season")
        case .newEpisodes: String(localized: "New Episodes")
        }
    }

    var detail: String? {
        switch kind {
        case .newSeries, .newSeason:
            return String(localized: "Season \(season)")
        case .newEpisodes:
            guard let episode else { return nil }
            return String(localized: "Season \(season), Episode \(episode)")
        }
    }

    static func accessibilityValue(badge: NativeMediaBarReleaseBadge?, playingTrailer: Bool) -> String {
        let label = badge.map { [$0.title, $0.detail].compactMap { $0 }.joined(separator: ", ") }
        return [label, playingTrailer ? String(localized: "Trailer playing") : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private struct AiredEpisode {
        let item: MediaItem
        let date: Date
        var season: Int { item.parentIndexNumber ?? 0 }
    }

    private struct SeasonDrop: Hashable {
        let seasonID: String
        let day: Int
    }

    static func seriesIDs(in slides: [NativeMediaBarSlide]) -> [String] {
        var seen = Set<String>()
        return slides.compactMap { slide in
            guard case .local(let item) = slide, item.type == "Series", !item.id.isEmpty,
                  seen.insert(item.id).inserted else { return nil }
            return item.id
        }
    }

    static func seasonToCheck(seriesID: String, recent: [MediaItem], now: Date,
                              days: NativeMediaBarSourceSettings.ReleaseDays) -> String? {
        possibleDrop(in: latestEpisodes(seriesID: seriesID, recent: recent, now: now, days: days))?.seasonID
    }

    static func classify(seriesID: String, recent: [MediaItem], fullSeason: [MediaItem]?, now: Date,
                         days: NativeMediaBarSourceSettings.ReleaseDays) -> NativeMediaBarReleaseBadge? {
        let latest = latestEpisodes(seriesID: seriesID, recent: recent, now: now, days: days)
        guard let newest = latest.first else { return nil }
        if let drop = possibleDrop(in: latest), let fullSeason {
            var seen = Set<String>()
            let present = fullSeason.filter {
                $0.seriesID == seriesID && $0.seasonID == drop.seasonID && ($0.parentIndexNumber ?? 0) == newest.season
                    && NativeMediaBarSourceSettings.isPresentEpisode($0) && seen.insert($0.id).inserted
            }
            let complete = present.count >= 3 && present.allSatisfy {
                NativeMediaBarSourceSettings.date($0.premiereDate).map(day) == drop.day
            }
            let recentIDs = latest.filter { $0.item.seasonID == drop.seasonID && day($0.date) == drop.day }.map(\.item.id)
            if complete && Set(recentIDs).isSubset(of: seen) {
                return NativeMediaBarReleaseBadge(kind: newest.season <= 1 ? .newSeries : .newSeason,
                                                  season: newest.season)
            }
        }
        return NativeMediaBarReleaseBadge(kind: .newEpisodes, season: newest.season, episode: newest.item.indexNumber)
    }

    private static func latestEpisodes(seriesID: String, recent: [MediaItem], now: Date,
                                       days: NativeMediaBarSourceSettings.ReleaseDays) -> [AiredEpisode] {
        var seen = Set<String>()
        let episodes = recent.compactMap { item -> AiredEpisode? in
            guard item.seriesID == seriesID, !item.id.isEmpty,
                  let date = NativeMediaBarSourceSettings.recentlyAired(item, now: now, days: days),
                  seen.insert(item.id).inserted else { return nil }
            return AiredEpisode(item: item, date: date)
        }
        guard let highestSeason = episodes.map(\.season).max() else { return [] }
        return episodes.filter { $0.season == highestSeason }.sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            return ($0.item.indexNumber ?? 0) > ($1.item.indexNumber ?? 0)
        }
    }

    private static func possibleDrop(in episodes: [AiredEpisode]) -> SeasonDrop? {
        var candidates: [SeasonDrop: Int] = [:]
        for episode in episodes {
            guard let id = episode.item.seasonID, !id.isEmpty else { continue }
            let drop = SeasonDrop(seasonID: id, day: day(episode.date))
            candidates[drop, default: 0] += 1
            if candidates[drop] == 3 { return drop }
        }
        return nil
    }

    private static func day(_ date: Date) -> Int {
        Int(floor(date.timeIntervalSince1970 / 86_400))
    }
}

extension MediaServer {
    func mediaBarReleaseBadges(seriesIDs: [String], days: NativeMediaBarSourceSettings.ReleaseDays,
                               now: Date = .now) async -> [String: NativeMediaBarReleaseBadge] {
        var badges: [String: NativeMediaBarReleaseBadge] = [:]
        for start in stride(from: 0, to: seriesIDs.count, by: 4) {
            if Task.isCancelled { break }
            let end = min(start + 4, seriesIDs.count)
            let loaded = await withTaskGroup(of: (String, NativeMediaBarReleaseBadge?).self) { group in
                for id in seriesIDs[start..<end] {
                    group.addTask { (id, await mediaBarReleaseBadge(seriesID: id, days: days, now: now)) }
                }
                var result: [String: NativeMediaBarReleaseBadge] = [:]
                for await (id, badge) in group { result[id] = badge }
                return result
            }
            badges.merge(loaded, uniquingKeysWith: { _, latest in latest })
        }
        return badges
    }

    private func mediaBarReleaseBadge(seriesID: String, days: NativeMediaBarSourceSettings.ReleaseDays,
                                      now: Date) async -> NativeMediaBarReleaseBadge? {
        let beginning = days.lowerBound(from: now)
        guard let recent = try? await page(.mediaBar(.releaseEpisodes(.series(seriesID, since: beginning))), timeout: 15).items,
              !Task.isCancelled else { return nil }
        let fullSeason: [MediaItem]?
        if let seasonID = NativeMediaBarReleaseBadge.seasonToCheck(seriesID: seriesID, recent: recent, now: now, days: days) {
            fullSeason = try? await page(.mediaBar(.releaseEpisodes(.season(seasonID))), timeout: 15).items
        } else {
            fullSeason = nil
        }
        guard !Task.isCancelled else { return nil }
        return NativeMediaBarReleaseBadge.classify(seriesID: seriesID, recent: recent, fullSeason: fullSeason,
                                                    now: now, days: days)
    }
}
