import Foundation

enum SeerrArrProvider: String, Sendable {
    case radarr, sonarr

    var title: String { self == .radarr ? "Radarr" : "Sonarr" }
}

enum SeerrArrTarget: Hashable, Sendable {
    case movie(tmdbID: Int)
    case series(tvdbID: Int)

    var provider: SeerrArrProvider { self.isMovie ? .radarr : .sonarr }

    var providerID: Int {
        switch self {
        case .movie(let id), .series(let id): id
        }
    }

    var queryKey: String { isMovie ? "tmdbId" : "tvdbId" }

    private var isMovie: Bool {
        if case .movie = self { return true }
        return false
    }
}

struct SeerrArrQueueCapability: Decodable {
    private enum CodingKeys: String, CodingKey {
        case enabled = "arrQueueAvailable"
        case legacyEnabled = "ArrQueueAvailable"
    }

    let available: Bool

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        available = try values.decodeIfPresent(Bool.self, forKey: .enabled)
            ?? values.decodeIfPresent(Bool.self, forKey: .legacyEnabled)
            ?? false
    }
}

struct SeerrArrWait {
    enum State: Equatable {
        case searching, notFound, notReleased, nextEpisode

        var title: String {
            switch self {
            case .searching: "Searching Indexers"
            case .notFound: "Not Found Yet"
            case .notReleased: "Not Available Yet"
            case .nextEpisode: "Waiting for the Next Episode"
            }
        }
    }

    let state: State
    var date: Date? = nil

    var nextPollDelay: Duration? {
        switch state {
        case .searching, .notFound: return SeerrDownloadProgress.refreshInterval
        case .notReleased, .nextEpisode:
            guard let date else { return nil }
            let seconds = date.timeIntervalSinceNow
            if seconds > 0 { return .seconds(seconds) }
            return seconds > -86_400 ? SeerrDownloadProgress.refreshInterval : nil
        }
    }
}

struct SeerrArrQueue: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        struct StatusMessage: Decodable, Sendable {
            let title: String?
            let messages: [String]?
        }

        let id: Int?
        let title: String?
        let status: String?
        let trackedDownloadState: String?
        let trackedDownloadStatus: String?
        let errorMessage: String?
        let statusMessages: [StatusMessage]?
        let size: Int64?
        let sizeleft: Int64?
        let timeleft: String?
        let downloadId: String?
        let seasonNumber: Int?

        var reason: String? {
            if let errorMessage, let message = nonempty(errorMessage) { return message }
            for group in statusMessages ?? [] {
                if let message = group.messages?.compactMap(nonempty).first { return message }
                if let title = group.title, let message = nonempty(title) { return message }
            }
            return nil
        }

        var snapshot: SeerrDownloadProgress.Snapshot? {
            let download = SeerrDownloadItem(size: size, sizeLeft: sizeleft, downloadId: downloadId,
                                             status: status, timeLeft: timeleft)
            let tracked = trackedDownloadState?.lowercased()
            guard tracked != "ignored", !download.isHeldBack else { return nil }
            let queueID = id.flatMap { $0 > 0 ? $0 : nil }
            guard let identity = download.identifier ?? queueID.map({ "queue:\($0)" }) else { return nil }
            let flagged = ["warning", "error"].contains(trackedDownloadStatus?.lowercased() ?? "")
            let forcedState: SeerrDownloadProgress.State?
            switch tracked {
            case "importblocked": forcedState = .importBlocked
            case "importpending", "importing": forcedState = flagged ? .importBlocked : .waitingForImport
            case "imported": forcedState = .waitingForImport
            case "failedpending", "failed": forcedState = .failed
            default: forcedState = nil
            }
            return SeerrDownloadProgress.Snapshot(identifier: identity, download: download,
                                                  forcedState: forcedState, reason: reason,
                                                  unhealthy: flagged, queueID: queueID)
        }

        private func nonempty(_ text: String) -> String? {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
    }

    private struct Season: Decodable, Sendable {
        let seasonNumber: Int
        let monitored: Bool?
        let episodeCount: Int?
        let episodeFileCount: Int?
        let nextAiring: String?

        var missingAired: Bool { (episodeCount ?? 0) > (episodeFileCount ?? 0) }
    }

    private enum CodingKeys: String, CodingKey {
        case service, observed = "inArr", monitored, canRemove, hasFile, isAvailable, releaseDate
        case lastSearchTime, searching, seasons, records = "items"
    }

    private let service: String?
    private let observed: Bool?
    private let monitored: Bool?
    private let canRemove: Bool?
    private let hasFile: Bool?
    private let isAvailable: Bool?
    private let releaseDate: String?
    private let lastSearchTime: String?
    private let searching: Bool?
    private let seasons: [Season]?
    private let records: [Item]?
    private var selectedSeasons: Set<Int> = []

    var provider: SeerrArrProvider? { service.flatMap { SeerrArrProvider(rawValue: $0.lowercased()) } }
    var inArr: Bool { observed == true }

    var items: [Item] {
        let all = records ?? []
        guard provider == .sonarr, !selectedSeasons.isEmpty else { return all }
        return all.filter { item in item.seasonNumber.map { selectedSeasons.contains($0) } ?? true }
    }

    var progress: SeerrDownloadProgress? {
        guard inArr else { return nil }
        return SeerrDownloadProgress.summarizeSnapshots(items.compactMap(\.snapshot))
    }

    var removableItem: Item? {
        guard inArr, canRemove == true, provider != nil, let id = progress?.stuckQueueID else { return nil }
        return items.first { $0.id == id }
    }

    var wait: SeerrArrWait? {
        guard inArr, monitored == true, items.isEmpty else { return nil }
        if searching == true { return SeerrArrWait(state: .searching) }
        switch provider {
        case .radarr:
            guard hasFile == false, let isAvailable else { return nil }
            if isAvailable { return SeerrArrWait(state: .notFound, date: Self.parseDate(lastSearchTime)) }
            return SeerrArrWait(state: .notReleased, date: Self.parseDate(releaseDate))
        case .sonarr:
            let watched = (seasons ?? []).filter { season in
                season.monitored == true
                    && (selectedSeasons.isEmpty ? season.seasonNumber > 0 : selectedSeasons.contains(season.seasonNumber))
            }
            if watched.contains(where: \.missingAired) { return SeerrArrWait(state: .notFound) }
            guard let next = watched.compactMap({ Self.parseDate($0.nextAiring) }).min() else { return nil }
            return SeerrArrWait(state: .nextEpisode, date: next)
        case nil:
            return nil
        }
    }

    func scoped(to seasons: [Int]) -> Self {
        var queue = self
        queue.selectedSeasons = Set(seasons)
        return queue
    }

    private static func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let timestamp = value.count == 10 ? value + "T00:00:00Z" : value
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)
    }
}
