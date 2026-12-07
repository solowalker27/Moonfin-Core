import Foundation
import SwiftUI

struct PlaybackUpcomingEpisode: Equatable {
    let title: String
    let season: Int
    let episode: Int
    let date: Date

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
    func load(now: Date = .now, calendar: Calendar = .current, isCurrent: () -> Bool,
              send: (URLRequest) async throws -> Data = MediaServer.sendRequest) async throws -> PlaybackUpcomingEpisode? {
        guard !Task.isCancelled, isCurrent() else { return nil }
        let server = MediaServer(session: episode.profile)
        let ping = try await send(ReleaseCalendarClient(server: server).request(.availability))
        guard !Task.isCancelled, isCurrent(),
              try JSONDecoder().decode(ReleaseCalendarAvailability.self, from: ping).supportsSeerr else { return nil }

        var detail = try server.request(path: ["Users", episode.profile.userID, "Items", episode.context.seriesID],
                                        query: [URLQueryItem(name: "Fields", value: "ProviderIds")])
        detail.timeoutInterval = 10
        let detailData = try await send(detail)
        guard !Task.isCancelled, isCurrent() else { return nil }
        let parent = try JSONDecoder().decode(MediaItem.self, from: detailData)
        guard parent.type == "Series", parent.id == episode.context.seriesID,
              let providerIDs = parent.providerIDs,
              let tvdbID = (providerIDs["Tvdb"] ?? providerIDs["tvdb"] ?? providerIDs["TVDB"]).flatMap(Int.init),
              tvdbID > 0 else { return nil }

        var wireCalendar = Calendar(identifier: .gregorian)
        wireCalendar.timeZone = calendar.timeZone
        let today = wireCalendar.startOfDay(for: now)
        guard let lastDay = wireCalendar.date(byAdding: .day, value: 90, to: today),
              let upperBound = wireCalendar.date(byAdding: .day, value: 1, to: lastDay) else { return nil }
        let window = ReleaseCalendarWindow(interval: DateInterval(start: today, end: upperBound), calendar: wireCalendar)
        let connection = MoonbaseFeatureConnection(server: server, companion: nil)
        var request = try connection.request(path: ["Moonfin", "Seerr", "Sonarr", "Calendar"], query: [
            URLQueryItem(name: "start", value: window.dateParameter(today)),
            URLQueryItem(name: "end", value: window.dateParameter(lastDay)),
        ])
        if let authorization = request.value(forHTTPHeaderField: "Authorization"), authorization.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + authorization.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 25
        let data = try await send(request)
        guard !Task.isCancelled, isCurrent() else { return nil }

        let rows = try JSONDecoder().decode([Airing].self, from: data)
        let seriesName = episode.context.seriesName ?? parent.name
        let earliest = rows.compactMap { $0.episode(series: tvdbID, title: seriesName, window: window) }
            .min { $0.date < $1.date }
        guard let earliest,
              (earliest.season == season && earliest.episode == number + 1)
                || (earliest.season == season + 1 && earliest.episode == 1) else { return nil }
        return earliest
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
                  let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(row.airDateUtc))
                      ?? (try? Date.ISO8601FormatStyle().parse(row.airDateUtc)), window.includes(date) else { return nil }
            let name = row.title.flatMap { $0.isEmpty || $0 == "TBA" ? nil : $0 } ?? title
            return PlaybackUpcomingEpisode(title: name, season: row.seasonNumber, episode: row.episodeNumber, date: date)
        }
    }
}

struct PlaybackUpcomingEpisodeCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let episode: PlaybackUpcomingEpisode
    let compact: Bool
    let remaining: Int?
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
