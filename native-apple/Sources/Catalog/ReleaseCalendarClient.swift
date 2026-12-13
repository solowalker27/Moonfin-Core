import Foundation

struct ReleaseCalendarWindow: Equatable, Sendable {
    let interval: DateInterval
    let calendar: Calendar

    init(monthContaining date: Date, calendar: Calendar = .current) {
        self.calendar = calendar
        interval = calendar.dateInterval(of: .month, for: date) ?? DateInterval(start: date, duration: 0)
    }

    init(interval: DateInterval, calendar: Calendar) {
        self.interval = interval
        self.calendar = calendar
    }

    func includes(_ date: Date) -> Bool { date >= interval.start && date < interval.end }

    func addingDays(_ count: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: count, to: date) ?? date
    }

    func day(_ text: String?) -> Date? {
        guard let text else { return nil }
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              calendar.component(.day, from: date) == parts[2] else { return nil }
        return date
    }

    func dateParameter(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

struct ReleaseCalendarEntry: Identifiable, Sendable {
    enum Release: String, CaseIterable, Codable, Identifiable, Sendable {
        case airing, cinema, digital, physical
        var id: Self { self }

        var title: String {
            switch self {
            case .airing: "Airing"
            case .cinema: "In Cinemas"
            case .digital: "Digital Release"
            case .physical: "Physical Release"
            }
        }
    }

    let id: String
    let title: String
    let date: Date
    let hasTime: Bool
    let release: Release
    var subtitle: String?
    var overview: String?
    var season: Int?
    var episode: Int?
    var libraryIDs: [String] = []
    var itemID: String?
    var playableID: String?
    var tvdbID: Int?
    var tmdbID: Int?
    var imdbID: String?
    var episodeBadge: ReleaseCalendarEpisodeBadge?
    var badge: String? { episodeBadge?.title }
    var posterURL: URL?
    var backdropURL: URL?
    var stillURL: URL?
    var providerHasFile = false
    var monitored = true

    var reminderKey: String? {
        if release == .airing {
            guard let tvdbID, let season, let episode else { return nil }
            return "episode:\(tvdbID):\(season):\(episode)"
        }
        if let tmdbID { return "movie:\(tmdbID)" }
        return imdbID.map { "movie:imdb:\($0)" }
    }

    fileprivate var reminderPayload: [String: Any] {
        var fields: [String: Any] = ["kind": release == .airing ? "episode" : "movie", "title": title]
        fields["subtitle"] = subtitle
        fields["seasonNumber"] = season
        fields["episodeNumber"] = episode
        fields["tvdbId"] = tvdbID
        fields["tmdbId"] = tmdbID
        fields["imdbId"] = imdbID
        return fields
    }
}

struct ReleaseCalendarFilter {
    var showSpecials = false
    var releases = Set(ReleaseCalendarEntry.Release.allCases)
    var libraryIDs: Set<String> = []
    var scope = ReleaseCalendarScope.everything
    var spoilerSafe = false

    var requiresProgress: Bool { scope == .myShows || spoilerSafe }

    func allows(_ entry: ReleaseCalendarEntry) -> Bool { allows(entry, progress: [:]) }

    func allows(_ entry: ReleaseCalendarEntry, progress: [String: ReleaseCalendarSeriesProgress]) -> Bool {
        guard releases.contains(entry.release), showSpecials || entry.season != 0,
              libraryIDs.isEmpty || !libraryIDs.isDisjoint(with: entry.libraryIDs) else { return false }
        guard scope == .myShows, entry.isEpisode else { return true }
        return entry.itemID.flatMap { progress[$0]?.followed } == true
    }

    func hidesSpoilers(_ entry: ReleaseCalendarEntry, progress: [String: ReleaseCalendarSeriesProgress]) -> Bool {
        spoilerSafe && entry.isEpisode && entry.itemID.flatMap { progress[$0]?.behind } == true
    }
}

struct ReleaseCalendarClient: Sendable {
    enum Source: String, Sendable { case sonarr = "Sonarr", radarr = "Radarr" }
    enum Endpoint {
        case calendar(source: Source, window: ReleaseCalendarWindow, includeUnmonitored: Bool)
        case availability
        case reminders
        case seriesProgress(ids: [String])
        case createReminder(entry: ReleaseCalendarEntry)
        case removeReminder(key: String)
    }

    let server: MediaServer
    var companion: PlexMoonbaseEndpoint? = nil

    private var connection: MoonbaseFeatureConnection { MoonbaseFeatureConnection(server: server, companion: companion) }

    func request(_ endpoint: Endpoint) throws -> URLRequest {
        let reminders = ["Moonfin", "Calendar", "Reminders"]
        switch endpoint {
        case .calendar(let source, let window, let unmonitored):
            let start = window.addingDays(-1, to: window.interval.start)
            let end = window.addingDays(1, to: window.interval.end)
            var query = [URLQueryItem(name: "start", value: window.dateParameter(start)),
                         URLQueryItem(name: "end", value: window.dateParameter(end))]
            if unmonitored { query.append(URLQueryItem(name: "unmonitored", value: "true")) }
            return try connection.request(path: ["Moonfin", "Seerr", source.rawValue, "Calendar"], query: query)
        case .availability:
            var request = try moonbaseRequest(path: ["Moonfin", "Ping"])
            request.timeoutInterval = 10
            return request
        case .reminders:
            return try moonbaseRequest(path: reminders)
        case .seriesProgress(let ids):
            guard !ids.isEmpty else { throw MediaServerError.invalidURL }
            return try server.request(path: ["Users", server.session.userID, "Items"], query: [
                URLQueryItem(name: "Ids", value: ids.joined(separator: ",")),
                URLQueryItem(name: "Fields", value: "RecursiveItemCount"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "false")
            ])
        case .createReminder(let entry):
            guard entry.reminderKey != nil else { throw MediaServerError.invalidResponse }
            let data = try JSONSerialization.data(withJSONObject: entry.reminderPayload)
            return try moonbaseRequest(path: reminders, method: "POST", body: data)
        case .removeReminder(let key):
            return try moonbaseRequest(path: reminders + [key], method: "DELETE")
        }
    }

    private func moonbaseRequest(path: [String], method: String = "GET", body: Data? = nil) throws -> URLRequest {
        var request = try connection.request(path: path, method: method, body: body)
        if let authorization = request.value(forHTTPHeaderField: "Authorization"), authorization.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + authorization.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func availability() async throws -> ReleaseCalendarAvailability {
        let data = try await connection.send(request(.availability))
        let status = try JSONDecoder().decode(ReleaseCalendarAvailability.self, from: data)
        return server.session.kind == .plex ? status.forPlexCompanion() : status
    }

    func load(window: ReleaseCalendarWindow, includeUnmonitored: Bool, sources: Set<Source> = [.sonarr, .radarr]) async throws
        -> [ReleaseCalendarEntry] {
        async let sonarr = sources.contains(.sonarr) ? load(.sonarr, window: window, includeUnmonitored: includeUnmonitored) : nil
        async let radarr = sources.contains(.radarr) ? load(.radarr, window: window, includeUnmonitored: includeUnmonitored) : nil
        let results = await [sonarr, radarr].compactMap { $0 }
        try Task.checkCancellation()
        let successful = results.compactMap { try? $0.get() }
        if successful.isEmpty, let first = results.first { _ = try first.get() }

        var seen = Set<String>()
        return successful.flatMap { $0 }.filter { seen.insert($0.id).inserted }.sorted {
            $0.precedes($1, calendar: window.calendar)
        }
    }

    func reminderKeys() async throws -> Set<String> {
        let data = try await connection.send(request(.reminders))
        let response = try JSONDecoder().decode(ReminderResponse.self, from: data)
        return Set((response.reminders ?? response.pascalCaseReminders ?? []).compactMap { $0.key ?? $0.pascalCaseKey })
    }

    func setReminder(_ enabled: Bool, entry: ReleaseCalendarEntry) async throws {
        guard let key = entry.reminderKey else { throw MediaServerError.invalidResponse }
        _ = try await connection.send(request(enabled ? .createReminder(entry: entry) : .removeReminder(key: key)))
    }

    static func decode(_ data: Data, source: Source, window: ReleaseCalendarWindow) throws -> [ReleaseCalendarEntry] {
        let decoder = JSONDecoder()
        switch source {
        case .sonarr:
            return try decoder.decode([SonarrEpisode].self, from: data).compactMap { $0.entry(window: window) }
        case .radarr:
            return try decoder.decode([RadarrFilm].self, from: data).flatMap { $0.entries(window: window) }
        }
    }

    private func load(_ source: Source, window: ReleaseCalendarWindow,
                      includeUnmonitored: Bool) async -> Result<[ReleaseCalendarEntry], Error> {
        do {
            let data = try await connection.send(request(.calendar(source: source, window: window, includeUnmonitored: includeUnmonitored)))
            return .success(try Self.decode(data, source: source, window: window))
        } catch { return .failure(error) }
    }

    private struct ReminderResponse: Decodable {
        struct Reminder: Decodable {
            let key: String?
            let pascalCaseKey: String?
            enum CodingKeys: String, CodingKey { case key, pascalCaseKey = "Key" }
        }
        let reminders: [Reminder]?
        let pascalCaseReminders: [Reminder]?
        enum CodingKeys: String, CodingKey { case reminders, pascalCaseReminders = "Reminders" }
    }
}

private struct SonarrEpisode: Decodable {
    struct Series: Decodable {
        let title: String?
        let tvdbId: Int?
        let tmdbId: Int?
        let imdbId: String?
        let images: [ReleaseCalendarArt]?
        let monitored: Bool?
    }

    let series: Series?
    let id: Int?
    let title: String?
    let overview: String?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let airDate: String?
    let airDateUtc: String?
    let finaleType: String?
    let images: [ReleaseCalendarArt]?
    let moonfinItemId: String?
    let moonfinEpisodeId: String?
    let moonfinLibraryIds: [String]?
    let hasFile: Bool?
    let monitored: Bool?

    func entry(window: ReleaseCalendarWindow) -> ReleaseCalendarEntry? {
        guard let series, let name = series.title else { return nil }
        let instant = airDateUtc.flatMap {
            (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0))
                ?? (try? Date.ISO8601FormatStyle().parse($0))
        }
        guard let date = instant ?? window.day(airDate), window.includes(date) else { return nil }
        let fallback = [series.tvdbId, seasonNumber, episodeNumber].compactMap { $0.map(String.init) }.joined(separator: ":")
        return ReleaseCalendarEntry(id: "sonarr:" + (id.map(String.init) ?? fallback), title: name, date: date,
            hasTime: instant != nil, release: .airing, subtitle: title == "TBA" ? nil : title, overview: overview,
            season: seasonNumber, episode: episodeNumber, libraryIDs: moonfinLibraryIds ?? [], itemID: moonfinItemId,
            playableID: moonfinEpisodeId, tvdbID: series.tvdbId.flatMap { $0 > 0 ? $0 : nil },
            tmdbID: series.tmdbId, imdbID: series.imdbId, episodeBadge: badge,
            posterURL: series.images?.releaseArtwork(.poster), backdropURL: series.images?.releaseArtwork(.fanart),
            stillURL: images?.releaseArtwork(.screenshot),
            providerHasFile: hasFile == true, monitored: monitored != false && series.monitored != false)
    }

    private var badge: ReleaseCalendarEpisodeBadge? {
        switch finaleType {
        case "series": .seriesFinale
        case "season": .seasonFinale
        case "midseason": .midseasonFinale
        default:
            if episodeNumber == 1, let seasonNumber, seasonNumber > 0 {
                seasonNumber == 1 ? .seriesPremiere : .seasonPremiere
            } else { nil }
        }
    }
}

private struct RadarrFilm: Decodable {
    let id: Int?
    let title: String?
    let overview: String?
    let tmdbId: Int?
    let imdbId: String?
    let inCinemas: String?
    let digitalRelease: String?
    let physicalRelease: String?
    let images: [ReleaseCalendarArt]?
    let hasFile: Bool?
    let monitored: Bool?
    let moonfinItemId: String?
    let moonfinLibraryIds: [String]?

    func entries(window: ReleaseCalendarWindow) -> [ReleaseCalendarEntry] {
        guard let title else { return [] }
        let tmdb = tmdbId.flatMap { $0 > 0 ? $0 : nil }
        let identity = (tmdb ?? id).map(String.init) ?? title
        let dates: [(ReleaseCalendarEntry.Release, String?)] = [(.cinema, inCinemas), (.digital, digitalRelease), (.physical, physicalRelease)]
        return dates.compactMap { release, value in
            guard let date = window.day(value), window.includes(date) else { return nil }
            return ReleaseCalendarEntry(id: "radarr:\(identity):\(release.rawValue)", title: title, date: date,
                hasTime: false, release: release, overview: overview, libraryIDs: moonfinLibraryIds ?? [],
                itemID: moonfinItemId, playableID: hasFile == true ? moonfinItemId : nil, tmdbID: tmdb, imdbID: imdbId,
                posterURL: images?.releaseArtwork(.poster), backdropURL: images?.releaseArtwork(.fanart),
                providerHasFile: hasFile == true, monitored: monitored != false)
        }
    }
}

private struct ReleaseCalendarArt: Decodable {
    enum Kind: String {
        case poster, fanart, screenshot

        var size: String {
            switch self {
            case .poster: "w500"
            case .fanart: "w1280"
            case .screenshot: "w780"
            }
        }
    }

    let coverType: String?
    let remoteUrl: String?
    let url: String?

    func remoteImage(for kind: Kind) -> URL? {
        guard coverType == kind.rawValue, let source = remoteUrl ?? url,
              var components = URLComponents(string: source),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil else { return nil }
        if host.lowercased() == "image.tmdb.org", components.percentEncodedPath.hasPrefix("/t/p/original/") {
            let filename = components.percentEncodedPath.dropFirst("/t/p/original/".count)
            components.percentEncodedPath = "/t/p/\(kind.size)/" + String(filename)
        }
        return components.url
    }
}

private extension Array where Element == ReleaseCalendarArt {
    func releaseArtwork(_ kind: ReleaseCalendarArt.Kind) -> URL? {
        reversed().lazy.compactMap { $0.remoteImage(for: kind) }.first
    }
}
