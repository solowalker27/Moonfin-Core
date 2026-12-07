#if os(iOS)
import Foundation
import SwiftUI

struct GlobalSmartWatch: Equatable, Sendable {
    let itemID: String
    let seriesID: String
    let seriesTitle: String
    let playedAt: Date
}

struct GlobalSmartReplacementBatch: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let watchedID: String
        let replacementID: String
    }

    let title: String
    var entries: [Entry]
}

struct GlobalSmartDownloadSettings: Codable, Equatable {
    static let readyRange = 1...10

    private(set) var enabledAt: Date?
    private(set) var processedThrough: Date?
    private(set) var keepReady = 1
    private var processedAtBoundary: Set<String> = []
    private var lastAppliedKeepReady: Int?
    private var replacementBatches: [String: GlobalSmartReplacementBatch]?

    var isEnabled: Bool { enabledAt != nil }
    var appliedKeepReady: Int {
        guard isEnabled else { return 0 }
        // Earlier settings only recorded the requested count.
        let stored = lastAppliedKeepReady ?? 0
        return stored > 0 ? min(stored, Self.readyRange.upperBound) : Self.readyRange.lowerBound
    }
    var isRaisingKeepReady: Bool { isEnabled && keepReady > appliedKeepReady }

    mutating func configure(enabled: Bool, keepReady: Int, now: Date) {
        self.keepReady = min(max(keepReady, Self.readyRange.lowerBound), Self.readyRange.upperBound)
        guard enabled != isEnabled else { return }
        enabledAt = enabled ? now : nil
        processedThrough = enabledAt
        processedAtBoundary.removeAll()
        lastAppliedKeepReady = enabled ? self.keepReady : nil
        replacementBatches = nil
    }

    var replacementSeriesIDs: [String] { replacementBatches?.keys.sorted() ?? [] }

    func replacements(for seriesID: String) -> GlobalSmartReplacementBatch? {
        replacementBatches?[seriesID]
    }

    mutating func storeReplacements(_ batch: GlobalSmartReplacementBatch, for seriesID: String) {
        if batch.entries.isEmpty {
            replacementBatches?[seriesID] = nil
            if replacementBatches?.isEmpty == true { replacementBatches = nil }
        } else {
            if replacementBatches == nil { replacementBatches = [:] }
            replacementBatches?[seriesID] = batch
        }
    }

    mutating func markKeepReadyApplied() {
        guard isEnabled else { return }
        lastAppliedKeepReady = keepReady
    }

    func accepts(_ watch: GlobalSmartWatch) -> Bool {
        guard let enabledAt, watch.playedAt > enabledAt else { return false }
        guard let processedThrough else { return true }
        return watch.playedAt > processedThrough
            || (watch.playedAt == processedThrough && !processedAtBoundary.contains(watch.itemID))
    }

    mutating func acknowledge(_ watches: [GlobalSmartWatch], handledSeries: Set<String>, playingItemID: String? = nil) {
        let pending = Dictionary(grouping: watches.filter(accepts), by: \.playedAt)
        for date in pending.keys.sorted() {
            guard let group = pending[date] else { continue }
            let handled = group.filter { handledSeries.contains($0.seriesID) && $0.itemID != playingItemID }
            guard !handled.isEmpty else { break }
            if processedThrough != date { processedAtBoundary.removeAll() }
            processedThrough = date
            processedAtBoundary.formUnion(handled.map(\.itemID))
            if handled.count < group.count { break }
        }
    }
}

@MainActor
enum GlobalSmartWatchHistory {
    struct Page {
        let watches: [GlobalSmartWatch]
        let receivedCount: Int
    }

    typealias Fetch = (Int, Int) async throws -> Page
    nonisolated static let pageSize = 100
    private static let maximumPages = 10

    static func read(after cutoff: Date, pageSize: Int = Self.pageSize, includeBoundary: Bool = false,
                     fetch: Fetch) async throws -> [GlobalSmartWatch] {
        var watches: [GlobalSmartWatch] = []
        var offset = 0
        for _ in 0..<maximumPages {
            try Task.checkCancellation()
            let page = try await fetch(offset, pageSize)
            let received = max(0, min(pageSize, page.receivedCount))
            watches.append(contentsOf: page.watches)
            offset += received
            guard received == pageSize, let oldest = page.watches.last?.playedAt,
                  includeBoundary ? oldest >= cutoff : oldest > cutoff else { break }
        }
        return watches
    }
}

struct GlobalSmartDownloadClient {
    let server: MediaServer

    static func supports(_ kind: ServerKind) -> Bool {
        kind == .jellyfin || kind == .emby
    }

    func historyRequest(offset: Int, limit: Int) throws -> URLRequest {
        guard Self.supports(server.session.kind), !server.session.token.isEmpty,
              offset >= 0, (1...GlobalSmartWatchHistory.pageSize).contains(limit) else { throw MediaServerError.invalidResponse }
        return try server.request(path: ["Users", server.session.userID, "Items"], query: [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "Episode"),
            URLQueryItem(name: "Filters", value: "IsPlayed"),
            URLQueryItem(name: "SortBy", value: "DatePlayed"),
            URLQueryItem(name: "SortOrder", value: "Descending"),
            URLQueryItem(name: "StartIndex", value: String(offset)),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Fields", value: "UserData,SeriesId,SeriesName")
        ])
    }

    func history(offset: Int, limit: Int, policy: DownloadNetworkPolicy) async throws -> GlobalSmartWatchHistory.Page {
        let request = try historyRequest(offset: offset, limit: limit)
        let data = try await server.send(policy.applyingRestriction(to: request))
        return try Self.decodeHistory(data)
    }

    static func decodeHistory(_ data: Data) throws -> GlobalSmartWatchHistory.Page {
        struct Row: Decodable {
            let item: MediaItem?

            init(from decoder: Decoder) throws { item = try? MediaItem(from: decoder) }
        }
        struct Page: Decodable {
            let items: [Row]
            enum CodingKeys: String, CodingKey { case items = "Items" }
        }

        let page = try JSONDecoder().decode(Page.self, from: data)
        let watches = page.items.compactMap { row -> GlobalSmartWatch? in
            guard let item = row.item, item.type == "Episode", !item.id.isEmpty,
                  let series = item.seriesID, !series.isEmpty,
                  item.userData?.played == true, let played = item.userData?.lastPlayed else { return nil }
            return GlobalSmartWatch(itemID: item.id, seriesID: series, seriesTitle: item.seriesName ?? String(localized: "Series"),
                                    playedAt: played)
        }
        return GlobalSmartWatchHistory.Page(watches: watches, receivedCount: page.items.count)
    }
}

struct GlobalSmartDownloadSettingsSection: View {
    @Environment(DownloadLibrary.self) private var downloads
    let accountID: String

    private var settings: GlobalSmartDownloadSettings { downloads.globalSmartSettings(for: accountID) }

    var body: some View {
        Section {
            Toggle("Smart Downloads", isOn: Binding(get: { settings.isEnabled }, set: { enabled in
                downloads.configureGlobalSmartDownloads(enabled: enabled, keepReady: settings.keepReady, accountID: accountID)
            }))
            .accessibilityIdentifier("settings.downloads.smart.enabled")
            if settings.isEnabled {
                Picker("Episodes to Keep Ready", selection: Binding(get: { settings.keepReady }, set: { count in
                    downloads.configureGlobalSmartDownloads(enabled: true, keepReady: count, accountID: accountID)
                })) {
                    ForEach(GlobalSmartDownloadSettings.readyRange, id: \.self) { count in
                        Text(count.formatted()).tag(count)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.downloads.smart.keepReady")
            }
        } footer: {
            Text("Moonfin downloads the next unwatched episodes for this profile and replaces watched Smart Downloads. Use Keep Download in Downloads to keep an episode.")
        }
    }
}
#endif
