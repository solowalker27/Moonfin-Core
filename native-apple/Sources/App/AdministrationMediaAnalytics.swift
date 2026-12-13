import Foundation
import SwiftUI

struct AdministrationLibraryAnalytics: Identifiable, Sendable {
    let id: String
    let name: String
    let counts: [AdministrationMediaMetric: Int]
    fileprivate let kind: String

    var metrics: [AdministrationMediaMetric] {
        switch kind {
        case "movies": [.movies]
        case "tvshows": [.series, .episodes]
        case "music": [.albums, .songs]
        case "musicvideos": [.musicVideos]
        case "books": [.books, .audiobooks]
        case "homevideos": [.videos, .photos]
        default: AdministrationMediaMetric.allCases.filter { $0 != .collections }
        }
    }

    var total: Int? {
        guard counts.count == metrics.count else { return nil }
        return counts.values.reduce(0) { total, count in
            let next = total.addingReportingOverflow(count)
            return next.overflow ? Int.max : next.partialValue
        }
    }

    fileprivate var insightTypes: [String] {
        switch kind {
        case "movies", "tvshows", "books": metrics.map(\.itemType)
        case "music": [AdministrationMediaMetric.songs.itemType, AdministrationMediaMetric.albums.itemType]
        default: []
        }
    }

    fileprivate init(library: AdministrationLibrary, id: String, counts: [AdministrationMediaMetric: Int] = [:]) {
        self.id = id
        name = library.name
        kind = library.collectionType?.lowercased() ?? ""
        self.counts = counts
    }

    fileprivate init(library: Self, counts: [AdministrationMediaMetric: Int]) {
        id = library.id
        name = library.name
        kind = library.kind
        self.counts = counts
    }
}

struct AdministrationLibraryInsights: Sendable {
    enum Dimension: CaseIterable, Hashable, Identifiable, Sendable {
        case genres, contributors, years, ratings, runtimes, containers, videoCodecs, audioCodecs

        var id: Self { self }
        var title: LocalizedStringResource {
            switch self {
            case .genres: "Genres"
            case .contributors: "Contributors"
            case .years: "Release Years"
            case .ratings: "Ratings"
            case .runtimes: "Runtime"
            case .containers: "Containers"
            case .videoCodecs: "Video Codecs"
            case .audioCodecs: "Audio Codecs"
            }
        }
    }

    private(set) var details: [Dimension: [String: Int]] = [:]
    private var spellings: [Dimension: [String: String]] = [:]

    fileprivate mutating func add(_ item: AdministrationAnalyticsItem, kind: String) {
        add(item.genres ?? [], to: .genres, oncePerItem: true)
        if let year = item.year, year > 0 { add([String(year)], to: .years) }
        if kind == "movies" || kind == "tvshows" {
            if let rating = item.rating { add([rating.uppercased()], to: .ratings) }
            if let ticks = item.ticks, ticks > 0 { add([Self.runtime(ticks)], to: .runtimes) }
        }
        if kind == "music" {
            add((item.artists ?? []) + (item.albumArtists ?? []).compactMap(\.name), to: .contributors, oncePerItem: true)
        } else if kind == "books" {
            let authors = (item.people ?? []).filter { ["writer", "author"].contains($0.type?.lowercased() ?? "") }
            add(authors.compactMap(\.name), to: .contributors, oncePerItem: true)
        }

        var containers: [String] = []
        for source in item.sources ?? [] {
            if let format = kind == "books" ? Self.bookFormat(source.path) : nil {
                containers.append(format)
            } else if (kind != "books" || containers.isEmpty), let container = Self.token(source.container) {
                containers.append(container)
            }
            let streams = source.streams ?? []
            add(streams.filter { Self.token($0.type) == "VIDEO" }.compactMap { Self.token($0.codec) }, to: .videoCodecs)
            add(streams.filter { Self.token($0.type) == "AUDIO" }.compactMap { Self.token($0.codec) }, to: .audioCodecs)
        }
        if containers.isEmpty, let format = (kind == "books" ? Self.bookFormat(item.path) : nil) ?? Self.token(item.container) {
            containers.append(format)
        }
        add(containers, to: .containers)
    }

    private mutating func add(_ values: [String], to dimension: Dimension, oncePerItem: Bool = false) {
        var seen: Set<String> = []
        for value in values {
            let spelling = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = spelling.lowercased()
            guard !key.isEmpty, !oncePerItem || seen.insert(key).inserted else { continue }
            let first = spellings[dimension, default: [:]][key, default: spelling]
            spellings[dimension, default: [:]][key] = first
            details[dimension, default: [:]][first, default: 0] += 1
        }
    }

    private static func token(_ value: String?) -> String? {
        value?.split(whereSeparator: { $0.isWhitespace || ",;|/".contains($0) }).first?.uppercased()
    }

    private static func bookFormat(_ path: String?) -> String? {
        guard let path else { return nil }
        let suffix = (path.replacingOccurrences(of: "\\", with: "/") as NSString).pathExtension.uppercased()
        let formats = ["EPUB", "PDF", "CBR", "CBZ", "CB7", "CBT", "CBA", "MOBI", "AZW", "AZW3", "FB2", "DJVU",
                       "M4B", "MP3", "AAC", "FLAC", "OPUS", "OGG", "WAV"]
        return formats.contains(suffix) ? suffix : nil
    }

    private static func runtime(_ ticks: Int64) -> String {
        switch ticks / 600_000_000 {
        case ..<15: "<15m"
        case 15..<30: "15–29m"
        case 30..<45: "30–44m"
        case 45..<60: "45–59m"
        case 60..<90: "60–89m"
        case 90..<120: "90–119m"
        default: "120m+"
        }
    }
}

private struct AdministrationAnalyticsItem: Decodable {
    struct Person: Decodable {
        let name: String?
        let type: String?

        private enum CodingKeys: String, CodingKey { case name = "Name", type = "Type" }
    }

    struct Source: Decodable {
        struct Stream: Decodable {
            let type: String?
            let codec: String?

            private enum CodingKeys: String, CodingKey { case type = "Type", codec = "Codec" }
        }

        let path: String?
        let container: String?
        let streams: [Stream]?

        private enum CodingKeys: String, CodingKey {
            case path = "Path", container = "Container", streams = "MediaStreams"
        }
    }

    let id: String
    let type: String
    let year: Int?
    let rating: String?
    let ticks: Int64?
    let genres: [String]?
    let artists: [String]?
    let albumArtists: [Person]?
    let people: [Person]?
    let path: String?
    let container: String?
    let sources: [Source]?

    private enum CodingKeys: String, CodingKey {
        case id = "Id", type = "Type", year = "ProductionYear", rating = "OfficialRating", ticks = "RunTimeTicks"
        case genres = "Genres", artists = "Artists", albumArtists = "AlbumArtists", people = "People"
        case path = "Path", container = "Container", sources = "MediaSources"
    }
}

extension ServerAdministrationClient {
    func libraryAnalyticsCounts(isCurrent: @escaping CurrentScope = { true }) async throws -> [AdministrationLibraryAnalytics] {
        let libraries = try await analyticsInventory(isCurrent: isCurrent)
        var results: [AdministrationLibraryAnalytics] = []
        for library in libraries {
            var counts: [AdministrationMediaMetric: Int] = [:]
            for metric in library.metrics {
                do {
                    counts[metric] = try await mediaCount(metric, parent: library.id, isCurrent: isCurrent)
                } catch MediaServerError.http(let status) where status == 401 || status == 403 {
                    throw MediaServerError.http(status)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    continue
                }
            }
            results.append(AdministrationLibraryAnalytics(library: library, counts: counts))
        }
        return results.sorted { lhs, rhs in
            if lhs.total != rhs.total { return (lhs.total ?? -1) > (rhs.total ?? -1) }
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            return nameOrder == .orderedSame ? lhs.id < rhs.id : nameOrder == .orderedAscending
        }
    }

    func libraryAnalyticsInsights(for library: AdministrationLibraryAnalytics,
                                  isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationLibraryInsights {
        let inventory = try await analyticsInventory(isCurrent: isCurrent)
        guard let current = inventory.first(where: { $0.id.utf8.elementsEqual(library.id.utf8) && $0.kind == library.kind }),
              !current.insightTypes.isEmpty else { throw MediaServerError.invalidResponse }
        let pageSize = 300
        let types = current.insightTypes
        var fields = current.kind == "books" ? "Genres,People,Path,MediaSources" : "Genres,MediaSources"
        if isEmby { fields += ",ProductionYear,OfficialRating" }
        var result = AdministrationLibraryInsights()
        var knownIDs: Set<String> = []
        var start = 0
        var expectedTotal: Int?
        repeat {
            let data = try await administrationRequest(path: ["Items"], query: [
                URLQueryItem(name: "ParentId", value: current.id),
                URLQueryItem(name: "IncludeItemTypes", value: types.joined(separator: ",")),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "Fields", value: fields),
                URLQueryItem(name: "SortBy", value: "SortName"),
                URLQueryItem(name: "SortOrder", value: "Ascending"),
                URLQueryItem(name: "StartIndex", value: String(start)),
                URLQueryItem(name: "Limit", value: String(pageSize)),
                URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
                URLQueryItem(name: "EnableImageTypes", value: "Primary"),
                URLQueryItem(name: "ImageTypeLimit", value: "1"),
            ], isCurrent: isCurrent)
            let page = try JSONDecoder().decode(AdministrationAnalyticsPage.self, from: data)
            guard page.total >= start, expectedTotal == nil || expectedTotal == page.total,
                  page.items.count == min(pageSize, page.total - start) else { throw MediaServerError.invalidResponse }
            for item in page.items {
                guard !item.id.isEmpty, types.contains(item.type), knownIDs.insert(item.id).inserted else {
                    throw MediaServerError.invalidResponse
                }
                result.add(item, kind: current.kind)
            }
            start += page.items.count
            expectedTotal = page.total
        } while start < (expectedTotal ?? 0)
        return result
    }

    private func analyticsInventory(isCurrent: @escaping CurrentScope) async throws -> [AdministrationLibraryAnalytics] {
        let data = try await administrationRequest(path: isEmby ? ["Library", "VirtualFolders", "Query"]
            : ["Library", "VirtualFolders"], isCurrent: isCurrent)
        let decoder = JSONDecoder()
        let folders = if isEmby {
            try decoder.decode(AdministrationAnalyticsFolders.self, from: data).items
        } else {
            try decoder.decode([AdministrationLibrary].self, from: data)
        }
        let identities = Dictionary(grouping: folders.compactMap(\.serverID), by: { $0 }).mapValues(\.count)
        return folders.compactMap { folder in
            guard let id = folder.serverID, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  identities[id] == 1 else { return nil }
            let library = AdministrationLibraryAnalytics(library: folder, id: id)
            return ["livetv", "live tv", "boxsets", "collections", "playlists"].contains(library.kind) ? nil : library
        }
    }
}

private struct AdministrationAnalyticsFolders: Decodable {
    let items: [AdministrationLibrary]
    private enum CodingKeys: String, CodingKey { case items = "Items" }
}

private struct AdministrationAnalyticsPage: Decodable {
    let items: [AdministrationAnalyticsItem]
    let total: Int
    private enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
}

struct AdministrationMediaAnalyticsView: View {
    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var libraries: [AdministrationLibraryAnalytics]?
    @State private var issue: AdministrationAnalyticsIssue?
    @State private var revision = 0

    var body: some View {
        List {
            if isCurrent() {
                if let issue {
                    issue.content { revision += 1 }
                } else if let libraries {
                    if libraries.isEmpty {
                        ContentUnavailableView("No Libraries", systemImage: "rectangle.stack")
                    }
                    ForEach(libraries) { library in
                        NavigationLink { [isCurrent] in
                            AdministrationLibraryAnalyticsView(client: client, library: library,
                                                               isCurrent: { @MainActor @Sendable in isCurrent() })
                        } label: {
                            LabeledContent {
                                if let total = library.total { Text(total.formatted()).monospacedDigit() }
                            } label: {
                                Text(library.name)
                            }
                        }
                        .accessibilityIdentifier("admin.analytics.library.\(library.id)")
                    }
                } else {
                    ProgressView("Loading Library Counts…")
                }
            }
        }
        .navigationTitle("Content Analytics")
        .toolbar {
            Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                .disabled(libraries == nil && issue == nil)
        }
        .task(id: revision) { await load(revision) }
    }

    private func load(_ revision: Int) async {
        guard isCurrent() else { return }
        issue = nil
        libraries = nil
        do {
            let values = try await client.libraryAnalyticsCounts(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent(), self.revision == revision else { return }
            libraries = values
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent(), self.revision == revision else { return }
            issue = AdministrationAnalyticsIssue(error)
        }
    }
}

private struct AdministrationLibraryAnalyticsView: View {
    let client: ServerAdministrationClient
    let library: AdministrationLibraryAnalytics
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var insights: AdministrationLibraryInsights?
    @State private var issue: AdministrationAnalyticsIssue?
    @State private var revision = 0

    var body: some View {
        List {
            if isCurrent() {
                if issue != .permission {
                    Section("Library Counts") {
                        ForEach(library.metrics) { metric in
                            let count = library.counts[metric]?.formatted()
                            LabeledContent {
                                if let count { Text(count).monospacedDigit() }
                                else { Text("Unavailable") }
                            } label: {
                                Text(metric.title)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(metric.title))
                            .accessibilityValue(count.map { Text($0) } ?? Text("Unavailable"))
                            .accessibilityIdentifier("admin.analytics.metric.\(metric.rawValue)")
                        }
                    }
                }
                if let issue {
                    issue.content { revision += 1 }
                } else if !library.insightTypes.isEmpty {
                    if let insights {
                        if insights.details.isEmpty {
                            ContentUnavailableView("No Library Insights", systemImage: "chart.bar")
                        }
                        ForEach(AdministrationLibraryInsights.Dimension.allCases) { dimension in
                            if let values = insights.details[dimension], !values.isEmpty {
                                Section {
                                    ForEach(values.keys.sorted { lhs, rhs in
                                        if values[lhs] != values[rhs] { return (values[lhs] ?? 0) > (values[rhs] ?? 0) }
                                        return lhs.localizedStandardCompare(rhs) == .orderedAscending
                                    }, id: \.self) { key in
                                        LabeledContent(key, value: (values[key] ?? 0).formatted())
                                    }
                                } header: {
                                    Text(dimension.title)
                                }
                            }
                        }
                    } else {
                        ProgressView("Loading Library Insights…")
                    }
                }
            }
        }
        .navigationTitle(library.name)
        .task(id: revision) { await load(revision) }
    }

    private func load(_ revision: Int) async {
        guard isCurrent(), !library.insightTypes.isEmpty else { return }
        if issue != .permission { issue = nil }
        insights = nil
        do {
            let values = try await client.libraryAnalyticsInsights(for: library, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent(), self.revision == revision else { return }
            issue = nil
            insights = values
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent(), self.revision == revision else { return }
            issue = AdministrationAnalyticsIssue(error)
        }
    }
}

private enum AdministrationAnalyticsIssue: Equatable {
    case permission, unavailable

    init(_ error: any Error) {
        if case MediaServerError.http(let status) = error, status == 401 || status == 403 { self = .permission }
        else { self = .unavailable }
    }

    @ViewBuilder
    func content(retry: @escaping () -> Void) -> some View {
        Section {
            switch self {
            case .permission: Label("Administrator Access Required", systemImage: "lock")
            case .unavailable: Label("Couldn’t Load Library Analytics", systemImage: "exclamationmark.circle")
            }
            Button("Retry", action: retry)
        }
    }
}
