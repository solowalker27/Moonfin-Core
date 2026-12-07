#if os(iOS)
import Foundation
import SwiftUI

struct SmartDownloadEpisode: Decodable, Identifiable {
    struct Playback: Decodable {
        let played: Bool?
        let lastPlayed: String?

        enum CodingKeys: String, CodingKey {
            case played = "Played"
            case lastPlayed = "LastPlayedDate"
        }
    }

    struct Source: Decodable {
        let id: String?
        let size: Int64?
        let runtimeTicks: Int64?

        enum CodingKeys: String, CodingKey {
            case id = "Id", size = "Size", runtimeTicks = "RunTimeTicks"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? fields.decode(String.self, forKey: .id)).flatMap { $0.isEmpty ? nil : $0 }
            size = (try? fields.decode(Int64.self, forKey: .size)).flatMap { $0 > 0 ? $0 : nil }
            runtimeTicks = try? fields.decode(Int64.self, forKey: .runtimeTicks)
        }
    }

    let id: String
    let title: String
    let season: Int?
    let number: Int?
    let runtimeTicks: Int64?
    let isMissing: Bool?
    let locationType: String?
    let premiereDate: String?
    let productionYear: Int?
    let officialRating: String?
    let playback: Playback?
    private let mediaSources: [Source]?

    var preferredSource: Source? { mediaSources?.first }
    var estimatedBytes: Int64? { preferredSource?.size }

    var presentationMetadata: DownloadPresentationMetadata? {
        DownloadPresentationMetadata(productionYear: productionYear, officialRating: officialRating)
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case title = "Name"
        case season = "ParentIndexNumber"
        case number = "IndexNumber"
        case runtimeTicks = "RunTimeTicks"
        case isMissing = "IsMissing"
        case locationType = "LocationType"
        case premiereDate = "PremiereDate"
        case productionYear = "ProductionYear"
        case officialRating = "OfficialRating"
        case playback = "UserData"
        case mediaSources = "MediaSources"
    }

    var lastPlayedAt: Date? { Self.serverDate(playback?.lastPlayed) }

    func isAvailable(at date: Date) -> Bool {
        guard isMissing != true, locationType?.caseInsensitiveCompare("virtual") != .orderedSame else { return false }
        return Self.serverDate(premiereDate).map { $0 <= date } ?? true
    }

    static func serverDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains("."))
        return try? format.parse(value)
    }
}

struct SmartDownloadRecord {
    let id: String
    let downloadedAt: Date?
    let automatic: Bool
    let kept: Bool
}

struct SmartDownloadPlan {
    let toQueue: [SmartDownloadEpisode]
    let toRemove: [String]
}

struct AutomaticDownloadStorageHold: Equatable {
    let count: Int
    let firstEpisodeTitle: String

    var message: String {
        if count == 1 {
            String(localized: "One episode is waiting for storage. \(firstEpisodeTitle) will download first.")
        } else {
            String(localized: "\(count) episodes are waiting for storage. \(firstEpisodeTitle) will download first.")
        }
    }
}

enum SmartDownloadPlanner {
    static let readyRange = 1...5

    static func storagePrefixCount(estimates: [Int64?], headroom: Int64?) -> Int {
        guard var remaining = headroom else { return estimates.count }
        for (index, estimate) in estimates.enumerated() {
            let bytes = max(0, estimate ?? 0)
            guard bytes <= remaining else { return index }
            remaining -= bytes
        }
        return estimates.count
    }

    static func plan(
        episodes: [SmartDownloadEpisode], records: [SmartDownloadRecord],
        inFlightIDs: Set<String>, skippedIDs: Set<String>, keepReady: Int,
        removeWatched: Bool, enabledAt: Date, playingItemID: String?,
        finishedAt: [String: Date], now: Date, readyRange: ClosedRange<Int> = Self.readyRange,
        minimumNewDownloads: Int = 0
    ) -> SmartDownloadPlan {
        var seen = Set<String>()
        let ordered = episodes
            .filter { $0.season != 0 && !$0.id.isEmpty && seen.insert($0.id).inserted }
            .sorted(by: airedBefore)
        let saved = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func watched(_ episode: SmartDownloadEpisode) -> Bool {
            episode.id != playingItemID && (episode.playback?.played == true || finishedAt[episode.id] != nil)
        }
        let removable = removeWatched ? ordered.filter { episode in
            guard watched(episode), let record = saved[episode.id], record.automatic, !record.kept,
                  let downloadedAt = record.downloadedAt else { return false }
            let serverWatchedAt = episode.playback?.played == true ? episode.lastPlayedAt : nil
            let latestWatch = [serverWatchedAt, finishedAt[episode.id]].compactMap { $0 }.max()
            return latestWatch.map { $0 > downloadedAt && $0 > enabledAt } ?? false
        }.map(\.id) : []

        let start = ordered.lastIndex(where: watched).map { ordered.index(after: $0) } ?? ordered.startIndex
        let next = ordered[start...].filter { $0.isAvailable(at: now) }
        let held = next.filter { saved[$0.id] != nil || inFlightIDs.contains($0.id) || $0.id == playingItemID }.count
        let target = min(max(keepReady, readyRange.lowerBound), readyRange.upperBound)
        let toQueue = next.lazy.filter {
            saved[$0.id] == nil && !inFlightIDs.contains($0.id) && !skippedIDs.contains($0.id) && $0.id != playingItemID
        }.prefix(max(0, minimumNewDownloads, target - held))
        return SmartDownloadPlan(toQueue: Array(toQueue), toRemove: removable)
    }

    static func airedBefore(_ first: SmartDownloadEpisode, _ second: SmartDownloadEpisode) -> Bool {
        (first.season ?? Int.max, first.number ?? Int.max, first.title, first.id) <
        (second.season ?? Int.max, second.number ?? Int.max, second.title, second.id)
    }
}

struct SmartDownloadSubscription: Codable, Hashable, Identifiable {
    let accountID: String
    let seriesID: String
    var title: String
    let enabledAt: Date
    var keepReady: Int
    var removeWatched: Bool
    var skippedIDs: Set<String> = []

    var id: String { seriesID }
}

struct SmartDownloadClient {
    struct PreparedDownload {
        let request: URLRequest
        let mediaSourceID: String?
        let quality: OfflineDownloadQuality
        let estimatedBytes: Int64?

        var useBackgroundTransfer: Bool { quality == .original }
    }

    let server: MediaServer

    func prepareDownload(_ episode: SmartDownloadEpisode, quality: OfflineDownloadQuality) throws -> PreparedDownload {
        guard OfflineDownloadQuality.canTranscode(kind: server.session.kind, type: "Episode") else {
            throw MediaServerError.invalidResponse
        }
        let source = episode.preferredSource
        let mediaSourceID = quality == .original ? nil : source?.id
        let request = try server.downloadRequest(for: episode.id, mediaSourceID: mediaSourceID, quality: quality)
        let estimate = DownloadStoragePolicy.estimate(runtimeTicks: episode.runtimeTicks, sourceRuntimeTicks: source?.runtimeTicks,
                                                      originalBytes: episode.estimatedBytes ?? 0, quality: quality)
        return PreparedDownload(request: request, mediaSourceID: mediaSourceID, quality: quality,
                                estimatedBytes: estimate > 0 ? estimate : nil)
    }

    private struct EpisodePage<Episode: Decodable>: Decodable {
        let items: [Episode]
        enum CodingKeys: String, CodingKey { case items = "Items" }
    }

    func episodes(for seriesID: String, wifiOnly: Bool = false) async throws -> [SmartDownloadEpisode] {
        try await episodes(for: seriesID, fields: "MediaSources", wifiOnly: wifiOnly)
    }

    func followedEpisodes(for seriesID: String, wifiOnly: Bool = false) async throws -> [AutoDownloadEpisode] {
        try await episodes(for: seriesID, fields: "MediaSources,DateCreated", wifiOnly: wifiOnly)
    }

    private func episodes<Episode: Decodable>(for seriesID: String, fields: String, wifiOnly: Bool = false) async throws -> [Episode] {
        var request = try server.request(path: ["Shows", seriesID, "Episodes"], query: [
            URLQueryItem(name: "UserId", value: server.session.userID),
            URLQueryItem(name: "EnableUserData", value: "true"),
            URLQueryItem(name: "EnableImages", value: "false"),
            URLQueryItem(name: "Fields", value: fields)
        ])
        if wifiOnly { request.allowsCellularAccess = false }
        let data = try await server.send(request)
        return try JSONDecoder().decode(EpisodePage<Episode>.self, from: data).items
    }
}

struct SmartDownloadControl: View {
    let library: DownloadLibrary
    let session: ServerSession
    let series: MediaItem

    @State private var showingSettings = false

    var body: some View {
        let enabled = library.smartSubscription(seriesID: series.id, accountID: session.accountID) != nil
        Button {
            showingSettings = true
        } label: {
            Label("Smart Downloads", systemImage: enabled ? "checkmark.circle" : "arrow.down.circle")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("detail.smartDownloads")
        .accessibilityValue(enabled ? "On" : "Off")
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                SmartDownloadSettings(library: library, session: session, seriesID: series.id, title: series.name)
            }
        }
    }
}

struct SmartDownloadSettings: View {
    let library: DownloadLibrary
    let session: ServerSession
    let seriesID: String
    let title: String

    @Environment(\.dismiss) private var dismiss
    @State private var keepReady = 2
    @State private var removeWatched = false
    @State private var clearSkipped = false

    private var subscription: SmartDownloadSubscription? {
        library.smartSubscription(seriesID: seriesID, accountID: session.accountID)
    }

    var body: some View {
        Form {
            Section {
                Stepper(value: $keepReady, in: SmartDownloadPlanner.readyRange) {
                    LabeledContent("Episodes to Keep Ready", value: keepReady.formatted())
                }
                Toggle("Remove Watched Episodes", isOn: $removeWatched)
            } header: {
                Text(title)
            } footer: {
                Text("Moonfin checks for the next unwatched episodes while the app is open. Automatic removal applies to watched Smart Downloads. Use Keep Download in Downloads to keep a file.")
            }
            if let subscription, !subscription.skippedIDs.isEmpty {
                Section {
                    Toggle("Include Skipped Episodes Again", isOn: $clearSkipped)
                } footer: {
                    Text("Smart Downloads skips episodes you cancel or delete.")
                }
            }
            if subscription != nil {
                Section {
                    Button("Turn Off Smart Downloads", role: .destructive) {
                        if library.stopSmartDownloads(seriesID: seriesID, accountID: session.accountID) { dismiss() }
                    }
                }
            }
        }
        .navigationTitle("Smart Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(subscription == nil ? "Enable" : "Save", action: save)
                    .accessibilityIdentifier("smartDownloads.save")
            }
        }
        .onAppear {
            if let subscription {
                keepReady = subscription.keepReady
                removeWatched = subscription.removeWatched
            }
        }
    }

    private func save() {
        guard library.configureSmartDownloads(
            seriesID: seriesID, title: title, accountID: session.accountID,
            keepReady: keepReady, removeWatched: removeWatched, clearSkipped: clearSkipped
        ) else { return }
        Task { await library.refreshSmartDownloads(session: session) }
        dismiss()
    }
}
#endif
