import Foundation
import SwiftUI

struct PlaybackUpcomingEpisode {
    let seriesName: String
    let episodeTitle: String?
    let season: Int
    let episode: Int
    let date: Date
    fileprivate(set) var reminder: ReleaseCalendarEntry?

    var title: String { episodeTitle ?? seriesName }

    func isUpcoming(now: Date = .now, calendar: Calendar = .current) -> Bool {
        date >= calendar.startOfDay(for: now)
    }
}

struct PlaybackUpcomingEpisodeLookup {
    let episode: PlaybackEpisodeBrowserRequest
    private let season: Int
    private let number: Int

    init?(episode: PlaybackEpisodeBrowserRequest) {
        guard Self.supports(episode.profile.kind), let season = episode.context.seasonNumber,
              let number = episode.context.episodeNumber, season >= 0, season < Int.max,
              number > 0, number < Int.max else { return nil }
        self.episode = episode
        self.season = season
        self.number = number
    }

    static func supports(_ kind: ServerKind) -> Bool { kind == .jellyfin || kind == .emby }

    @MainActor
    func load(now: Date = .now, calendar: Calendar = .current, allowsSonarr: Bool = true, isCurrent: () -> Bool,
              send: (URLRequest) async throws -> Data = MediaServer.sendRequest) async throws -> PlaybackUpcomingEpisode? {
        guard !Task.isCancelled, isCurrent() else { return nil }
        let server = MediaServer(session: episode.profile)
        let ping = try await send(ReleaseCalendarClient(server: server).request(.availability))
        guard !Task.isCancelled, isCurrent() else { return nil }
        let availability = try JSONDecoder().decode(ReleaseCalendarAvailability.self, from: ping)
        let usesSonarr = allowsSonarr && availability.supportsSeerr
        guard usesSonarr || availability.allowsTMDbProxy else { return nil }

        var detail = try server.request(path: ["Users", episode.profile.userID, "Items", episode.context.seriesID],
                                        query: [URLQueryItem(name: "Fields", value: "ProviderIds")])
        detail.timeoutInterval = 10
        let detailData = try await send(detail)
        guard !Task.isCancelled, isCurrent() else { return nil }
        let parent = try JSONDecoder().decode(MediaItem.self, from: detailData)
        guard parent.type == "Series", parent.id == episode.context.seriesID, let providerIDs = parent.providerIDs else { return nil }
        let seriesName = episode.context.seriesName ?? parent.name
        let tvdbID = (providerIDs["Tvdb"] ?? providerIDs["tvdb"] ?? providerIDs["TVDB"]).flatMap(Int.init)
        let tmdbID = (providerIDs["Tmdb"] ?? providerIDs["tmdb"] ?? providerIDs["TMDB"]).flatMap(Int.init)

        func withReminder(_ airing: PlaybackUpcomingEpisode) -> PlaybackUpcomingEpisode {
            guard availability.supportsReminders, let tvdbID, tvdbID > 0 else { return airing }
            var airing = airing
            airing.reminder = ReleaseCalendarEntry(id: "episode:\(tvdbID):\(airing.season):\(airing.episode)",
                title: parent.name, date: airing.date, hasTime: false, release: .airing, subtitle: airing.episodeTitle,
                season: airing.season, episode: airing.episode, tvdbID: tvdbID,
                tmdbID: tmdbID, imdbID: providerIDs["Imdb"] ?? providerIDs["imdb"] ?? providerIDs["IMDB"])
            return airing
        }

        var wireCalendar = Calendar(identifier: .gregorian)
        wireCalendar.timeZone = calendar.timeZone
        let today = wireCalendar.startOfDay(for: now)
        guard let lastDay = wireCalendar.date(byAdding: .day, value: 90, to: today),
              let upperBound = wireCalendar.date(byAdding: .day, value: 1, to: lastDay) else { return nil }
        let window = ReleaseCalendarWindow(interval: DateInterval(start: today, end: upperBound), calendar: wireCalendar)
        let connection = MoonbaseFeatureConnection(server: server, companion: nil)
        if usesSonarr, let tvdbID, tvdbID > 0 {
            let firstAiring = try? await earliestSonarrAiring(seriesID: tvdbID, seriesName: seriesName,
                                                             window: window, lastDay: lastDay, connection: connection, send: send)
            guard !Task.isCancelled, isCurrent() else { return nil }
            if let firstAiring { return follows(firstAiring) ? withReminder(firstAiring) : nil }
        }

        guard availability.allowsTMDbProxy, let tmdbID, tmdbID > 0 else { return nil }
        let request = try moonbaseRequest(connection, path: ["Moonfin", "Tmdb", "NextEpisode"],
                                          query: [URLQueryItem(name: "tmdbId", value: String(tmdbID))], timeout: 10)
        let data = try await send(request)
        guard !Task.isCancelled, isCurrent(), let payload = try? JSONDecoder().decode(TMDbAiring.self, from: data),
              let airing = payload.episode(seriesName: seriesName, window: window), airing.date >= today,
              follows(airing) else { return nil }
        return withReminder(airing)
    }

    @MainActor
    private func earliestSonarrAiring(seriesID: Int, seriesName: String, window: ReleaseCalendarWindow, lastDay: Date,
                                      connection: MoonbaseFeatureConnection, send: (URLRequest) async throws -> Data)
        async throws -> PlaybackUpcomingEpisode? {
        let request = try moonbaseRequest(connection, path: ["Moonfin", "Seerr", "Sonarr", "Calendar"], query: [
            URLQueryItem(name: "start", value: window.dateParameter(window.interval.start)),
            URLQueryItem(name: "end", value: window.dateParameter(lastDay)),
        ], timeout: 25)
        let rows = try JSONDecoder().decode([Airing].self, from: await send(request))
        return rows.compactMap { $0.episode(series: seriesID, title: seriesName, window: window) }.min { $0.date < $1.date }
    }

    private func follows(_ airing: PlaybackUpcomingEpisode) -> Bool {
        (airing.season == season && airing.episode == number + 1) || (airing.season == season + 1 && airing.episode == 1)
    }

    private func moonbaseRequest(_ connection: MoonbaseFeatureConnection, path: [String], query: [URLQueryItem],
                                 timeout: TimeInterval) throws -> URLRequest {
        var request = try connection.request(path: path, query: query)
        if let authorization = request.value(forHTTPHeaderField: "Authorization"), authorization.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + authorization.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = timeout
        return request
    }

    private static func knownEpisodeTitle(_ name: String?) -> String? {
        name.flatMap { $0.isEmpty || $0 == "TBA" ? nil : $0 }
    }

    private static func timestamp(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    private struct TMDbAiring: Decodable {
        let success: Bool
        let airDate: String?
        let seasonNumber: Int?
        let episodeNumber: Int?
        let name: String?

        func episode(seriesName: String, window: ReleaseCalendarWindow) -> PlaybackUpcomingEpisode? {
            guard success, let airDate, let seasonNumber, let episodeNumber, seasonNumber >= 0, episodeNumber > 0 else { return nil }
            let date: Date?
            if airDate.count == 10 {
                date = window.day(airDate).flatMap { window.dateParameter($0) == airDate ? $0 : nil }
            } else {
                date = PlaybackUpcomingEpisodeLookup.timestamp(airDate)
            }
            guard let date else { return nil }
            return PlaybackUpcomingEpisode(seriesName: seriesName, episodeTitle: PlaybackUpcomingEpisodeLookup.knownEpisodeTitle(name),
                                           season: seasonNumber, episode: episodeNumber, date: date)
        }
    }

    private struct Airing: Decodable {
        private struct Episode: Decodable {
            struct Series: Decodable {
                let tvdbId: Int

                private enum CodingKeys: CodingKey { case tvdbId }

                init(from decoder: Decoder) throws {
                    let values = try decoder.container(keyedBy: CodingKeys.self)
                    if let number = try? values.decode(Int.self, forKey: .tvdbId) {
                        tvdbId = number
                    } else if let number = try Int(values.decode(String.self, forKey: .tvdbId)) {
                        tvdbId = number
                    } else {
                        throw MediaServerError.invalidResponse
                    }
                }
            }

            let series: Series
            let airDateUtc: String
            let seasonNumber: Int
            let episodeNumber: Int
            let title: String?
        }

        private let row: Episode?

        init(from decoder: Decoder) { row = try? Episode(from: decoder) }

        func episode(series: Int, title: String, window: ReleaseCalendarWindow) -> PlaybackUpcomingEpisode? {
            guard let row, row.series.tvdbId == series, row.seasonNumber >= 0, row.episodeNumber > 0,
                  let date = PlaybackUpcomingEpisodeLookup.timestamp(row.airDateUtc), window.includes(date) else { return nil }
            return PlaybackUpcomingEpisode(seriesName: title, episodeTitle: PlaybackUpcomingEpisodeLookup.knownEpisodeTitle(row.title),
                                           season: row.seasonNumber, episode: row.episodeNumber, date: date)
        }
    }
}

struct PlaybackUpcomingEpisodeCard: View {
    struct ReminderAccess {
        let entry: ReleaseCalendarEntry
        let client: ReleaseCalendarClient
        let isCurrent: @MainActor () -> Bool
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    let episode: PlaybackUpcomingEpisode
    let compact: Bool
    let remaining: Int?
    var reminderAccess: ReminderAccess?
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Upcoming Episode").font(.subheadline).foregroundStyle(.secondary)
                    Text(episode.title)
                        .font(compact ? .subheadline : .headline)
                        .lineLimit(compact && !typeSize.isAccessibilitySize ? 1 : 3)
                        .accessibilityAddTraits(.isHeader)
                    Text("S\(episode.season) · E\(episode.episode)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Season \(episode.season), Episode \(episode.episode)"))
                        .accessibilityIdentifier("playback.upcoming-air-date.episode-number")
                    airingDate
                        .font(.caption)
                        .accessibilityIdentifier("playback.upcoming-air-date.date")
                }
                Spacer(minLength: 4)
                Button("Done", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("playback.upcoming-air-date.dismiss")
            }
            #if os(iOS)
            if let reminderAccess {
                PlaybackUpcomingEpisodeReminderButton(access: reminderAccess)
            }
            #endif
            if let remaining {
                let duration = Duration.seconds(remaining).formatted(.units(allowed: [.seconds], width: .wide))
                Text("Closing in \(duration)")
                    .font(.caption.monospacedDigit())
                    .accessibilityIdentifier("playback.upcoming-air-date.countdown")
            }
        }
        .padding(compact ? 12 : 20)
        .frame(maxWidth: compact ? 240 : 310, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: compact ? 18 : 24))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.upcoming-air-date")
    }

    private var airingDate: Text {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let airing = calendar.startOfDay(for: episode.date)
        let days = calendar.dateComponents([.day], from: today, to: airing).day ?? 0
        let date = episode.date.formatted(.dateTime.month(.abbreviated).day())
        return switch days {
        case 0: Text("Today (\(date))")
        case 1: Text("Tomorrow (\(date))")
        default: Text("In \(days) days (\(date))")
        }
    }
}

#if os(iOS)
private struct PlaybackUpcomingEpisodeReminderButton: View {
    let access: PlaybackUpcomingEpisodeCard.ReminderAccess
    @State private var isSet: Bool?
    @State private var pending: Bool?
    @State private var updateFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let isSet, access.isCurrent() {
                Button(isSet ? "Remove Reminder" : "Remind Me", systemImage: isSet ? "bell.slash" : "bell") {
                    guard access.isCurrent(), pending == nil else { return }
                    updateFailed = false
                    pending = !isSet
                }
                .buttonStyle(.bordered)
                .disabled(pending != nil)
                .accessibilityIdentifier("playback.upcoming-air-date.reminder")

                if updateFailed {
                    Text("Couldn't save the reminder").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .task {
            guard access.isCurrent(), !Task.isCancelled, let key = access.entry.reminderKey,
                  let keys = try? await access.client.reminderKeys(), !Task.isCancelled, access.isCurrent() else { return }
            isSet = keys.contains(key)
        }
        .task(id: pending) {
            guard let pending, !Task.isCancelled, access.isCurrent() else { return }
            do {
                try await access.client.setReminder(pending, entry: access.entry)
                guard !Task.isCancelled, access.isCurrent() else { return }
                isSet = pending
            } catch {
                guard !Task.isCancelled, access.isCurrent() else { return }
                updateFailed = true
            }
            self.pending = nil
        }
    }
}
#endif
