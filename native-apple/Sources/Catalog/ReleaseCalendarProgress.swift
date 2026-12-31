import Foundation

enum ReleaseCalendarScope: String, Codable, CaseIterable, Identifiable {
    case everything, myShows

    var id: Self { self }
    var title: String {
        switch self {
        case .everything: "All Releases"
        case .myShows: "My Shows"
        }
    }
}

struct ReleaseCalendarSeriesProgress: Equatable, Sendable {
    var favorite = false
    var started = false
    var unplayed = 0

    var followed: Bool { favorite || started }
    var behind: Bool { started && unplayed > 0 }
}

struct ReleaseCalendarPresentation {
    let subtitle: String?
    let overview: String?
    let imageURL: URL?
}

extension ReleaseCalendarEntry {
    enum Availability: Equatable {
        case available, upcoming, missing

        var title: String {
            switch self {
            case .available: "Available"
            case .upcoming: "Upcoming"
            case .missing: "Missing"
            }
        }
    }

    var isEpisode: Bool { release == .airing }

    func availability(at time: Date, calendar: Calendar) -> Availability {
        if playableID != nil { return .available }
        return releaseCutoff(calendar: calendar) > time ? .upcoming : .missing
    }

    func releaseCutoff(calendar: Calendar) -> Date {
        hasTime ? date : calendar.dateInterval(of: .day, for: date)?.end ?? date
    }

    func presentation(hidingSpoilers: Bool) -> ReleaseCalendarPresentation {
        ReleaseCalendarPresentation(subtitle: hidingSpoilers ? nil : subtitle,
                                    overview: hidingSpoilers ? nil : overview,
                                    imageURL: hidingSpoilers ? posterURL : stillURL ?? posterURL)
    }
}

extension ReleaseCalendarClient {
    func seriesProgress(for entries: [ReleaseCalendarEntry]) async -> [String: ReleaseCalendarSeriesProgress] {
        if server.session.kind == .plex { return await plexSeriesProgress(for: entries) }
        var progress: [String: ReleaseCalendarSeriesProgress] = [:]
        for batch in Self.seriesProgressBatches(for: entries) {
            guard !Task.isCancelled else { break }
            guard let request = try? request(.seriesProgress(ids: batch)),
                  let data = try? await server.send(request),
                  let decoded = try? Self.decodeSeriesProgress(data) else { continue }
            progress.merge(decoded) { _, newest in newest }
        }
        return progress
    }

    private func plexSeriesProgress(for entries: [ReleaseCalendarEntry]) async -> [String: ReleaseCalendarSeriesProgress] {
        var progress: [String: ReleaseCalendarSeriesProgress] = [:]
        for batch in Self.seriesProgressBatches(for: entries, size: 8) {
            guard !Task.isCancelled else { break }
            await withTaskGroup(of: [String: ReleaseCalendarSeriesProgress].self) { group in
                for id in batch {
                    group.addTask {
                        guard let request = try? server.request(for: .detail(id)),
                              let data = try? await server.send(request),
                              let decoded = try? PlexCatalog.decodeCalendarSeriesProgress(data),
                              let series = decoded[id] else { return [:] }
                        return [id: series]
                    }
                }
                for await values in group { progress.merge(values) { _, latest in latest } }
            }
        }
        return progress
    }

    static func seriesProgressBatches(for entries: [ReleaseCalendarEntry], size: Int = 50) -> [[String]] {
        let ids = Set(entries.filter(\.isEpisode).compactMap(\.itemID).filter { !$0.isEmpty }).sorted()
        return stride(from: 0, to: ids.count, by: size).map { start in
            Array(ids[start..<min(start + size, ids.count)])
        }
    }

    static func decodeSeriesProgress(_ data: Data) throws -> [String: ReleaseCalendarSeriesProgress] {
        let response = try JSONDecoder().decode(ReleaseCalendarSeriesProgressResponse.self, from: data)
        return (response.items ?? []).reduce(into: [:]) { progress, item in
            guard let id = item.id, !id.isEmpty, let user = item.userData else { return }
            let unplayed = max(0, user.unplayed ?? 0)
            let hasWatchedEpisodes = item.recursiveCount.map { unplayed < $0 } ?? false
            progress[id] = ReleaseCalendarSeriesProgress(
                favorite: user.favorite == true,
                started: user.played == true || hasWatchedEpisodes || user.lastPlayedDate != nil,
                unplayed: unplayed
            )
        }
    }
}

private struct ReleaseCalendarSeriesProgressResponse: Decodable {
    struct Item: Decodable {
        struct UserData: Decodable {
            let favorite: Bool?
            let played: Bool?
            let unplayed: Int?
            let lastPlayedDate: String?

            private enum CodingKeys: String, CodingKey {
                case favorite = "IsFavorite", played = "Played", unplayed = "UnplayedItemCount"
                case lastPlayedDate = "LastPlayedDate"
            }
        }

        let id: String?
        let recursiveCount: Int?
        let userData: UserData?

        private enum CodingKeys: String, CodingKey {
            case id = "Id", recursiveCount = "RecursiveItemCount", userData = "UserData"
        }
    }

    let items: [Item]?

    private enum CodingKeys: String, CodingKey { case items = "Items" }
}
