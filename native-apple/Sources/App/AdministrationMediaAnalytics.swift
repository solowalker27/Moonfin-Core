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

struct AdministrationAnalyticsCategoryItem: Identifiable, Equatable, Sendable {
    fileprivate struct Origin: Equatable, Sendable {
        let libraryID: String
        let offset: Int
    }

    let id: String
    let name: String
    let year: Int?
    let parentName: String?
    fileprivate let type: String
    fileprivate var origins: [Origin]

    fileprivate init?(item: AdministrationAnalyticsItem, origins: [Origin]) {
        guard let name = item.name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !item.id.isEmpty, item.id == item.id.trimmingCharacters(in: .whitespacesAndNewlines),
              !item.id.contains("/"), !item.id.contains("\\"), ![".", ".."].contains(item.id) else { return nil }
        id = item.id
        self.name = name
        year = item.year
        parentName = item.seriesName ?? item.albumArtist
        type = item.type
        self.origins = origins
    }
}

struct AdministrationAnalyticsCategory: Sendable {
    fileprivate enum Scope: Sendable {
        case library(AdministrationLibraryAnalytics)
        case allLibraries([AdministrationLibraryAnalytics])
    }

    let dimension: AdministrationLibraryInsights.Dimension
    let key: String
    let items: [AdministrationAnalyticsCategoryItem]
    fileprivate let scope: Scope
    fileprivate let accountID: String

    var accessibilityID: String {
        let kind = dimension == .videoCodecs ? "codec" : dimension.rawValue
        return "admin.analytics.\(kind).\(key)"
    }
}

enum AdministrationAnalyticsCategoryError: Error { case changed }

struct AdministrationLibraryInsights: Sendable {
    enum Dimension: String, CaseIterable, Hashable, Identifiable, Sendable {
        case genres, contributors, years, ratings, runtimes, containers, videoCodecs, audioCodecs

        fileprivate static let technical: [Self] = [.containers, .videoCodecs, .audioCodecs]
        fileprivate static let libraryCategories: [Self] = [.genres, .ratings] + technical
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
    private var matchingItems: [Dimension: [String: [AdministrationAnalyticsCategoryItem]]] = [:]
    private let library: AdministrationLibraryAnalytics
    private let accountID: String

    fileprivate init(library: AdministrationLibraryAnalytics, accountID: String) {
        self.library = library
        self.accountID = accountID
    }

    func category(_ dimension: Dimension, key: String) -> AdministrationAnalyticsCategory? {
        let normalized = Self.categoryKey(key)
        guard let items = matchingItems[dimension]?[normalized], !items.isEmpty,
              let label = spellings[dimension]?[normalized] else { return nil }
        return AdministrationAnalyticsCategory(dimension: dimension, key: label, items: items,
                                               scope: .library(library), accountID: accountID)
    }

    fileprivate mutating func add(_ item: AdministrationAnalyticsItem, offset: Int) {
        let kind = library.kind
        if let year = item.year, year > 0 { add([String(year)], to: .years) }
        if kind == "movies" || kind == "tvshows" {
            if let ticks = item.ticks, ticks > 0 { add([Self.runtime(ticks)], to: .runtimes) }
        }
        if kind == "music" {
            add((item.artists ?? []) + (item.albumArtists ?? []).compactMap(\.name), to: .contributors, oncePerItem: true)
        } else if kind == "books" {
            let authors = (item.people ?? []).filter { ["writer", "author"].contains($0.type?.lowercased() ?? "") }
            add(authors.compactMap(\.name), to: .contributors, oncePerItem: true)
        }

        let row = AdministrationAnalyticsCategoryItem(item: item, origins: [.init(libraryID: library.id, offset: offset)])
        for dimension in Dimension.libraryCategories {
            let values = item.categoryValues(in: dimension, libraryKind: kind)
            add(values, to: dimension, oncePerItem: dimension == .genres)
            if let row {
                for key in Set(values.map(Self.categoryKey)) where !key.isEmpty {
                    matchingItems[dimension, default: [:]][key, default: []].append(row)
                }
            }
        }
    }

    fileprivate static func categoryKey(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private mutating func add(_ values: [String], to dimension: Dimension, oncePerItem: Bool = false) {
        var seen: Set<String> = []
        for value in values {
            let spelling = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = Self.categoryKey(spelling)
            guard !key.isEmpty, !oncePerItem || seen.insert(key).inserted else { continue }
            let first = spellings[dimension, default: [:]][key, default: spelling]
            spellings[dimension, default: [:]][key] = first
            details[dimension, default: [:]][first, default: 0] += 1
        }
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
    let name: String?
    let seriesName: String?
    let albumArtist: String?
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

    func categoryValues(in dimension: AdministrationLibraryInsights.Dimension, libraryKind: String) -> [String] {
        switch dimension {
        case .genres:
            return genres ?? []
        case .ratings:
            guard libraryKind == "movies" || libraryKind == "tvshows", let rating else { return [] }
            return [rating.uppercased()]
        default:
            return technicalValues(in: dimension, isBook: libraryKind == "books")
        }
    }

    func technicalValues(in dimension: AdministrationLibraryInsights.Dimension, isBook: Bool) -> [String] {
        switch dimension {
        case .containers: containers(isBook: isBook)
        case .videoCodecs: codecs(streamType: "VIDEO")
        case .audioCodecs: codecs(streamType: "AUDIO")
        default: []
        }
    }

    private func codecs(streamType: String) -> [String] {
        (sources ?? []).flatMap { source in
            (source.streams ?? []).filter { Self.token($0.type) == streamType }.compactMap { Self.token($0.codec) }
        }
    }

    private func containers(isBook: Bool) -> [String] {
        var values: [String] = []
        for source in sources ?? [] {
            if let format = isBook ? Self.bookFormat(source.path) : nil {
                values.append(format)
            } else if (!isBook || values.isEmpty), let value = Self.token(source.container) {
                values.append(value)
            }
        }
        if values.isEmpty, let value = (isBook ? Self.bookFormat(path) : nil) ?? Self.token(container) {
            values.append(value)
        }
        return values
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

    private enum CodingKeys: String, CodingKey {
        case id = "Id", type = "Type", name = "Name", seriesName = "SeriesName", albumArtist = "AlbumArtist"
        case year = "ProductionYear", rating = "OfficialRating", ticks = "RunTimeTicks"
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
        let current = try await analyticsLibrary(library, isCurrent: isCurrent)
        var result = AdministrationLibraryInsights(library: current, accountID: currentAccountID)
        try await enumerateAnalyticsItems(in: current, isCurrent: isCurrent) { item, start in
            result.add(item, offset: start)
        }
        return result
    }

    func allLibraryTechnicalProfile(for surfaced: [AdministrationLibraryAnalytics],
                                    isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationAllLibraryTechnicalProfile {
        struct Entry {
            let sample: AdministrationTechnicalSample
            var origins: [AdministrationAnalyticsCategoryItem.Origin]
            var row: AdministrationAnalyticsCategoryItem?
        }

        let libraries = try await matchedTechnicalLibraries(for: surfaced, isCurrent: isCurrent)
        var totals: [AdministrationLibraryInsights.Dimension: [String: Int]] = [:]
        var entries: [String: Entry] = [:]
        var orderedIDs: [String] = []
        for library in libraries {
            try await enumerateAnalyticsItems(in: library, isCurrent: isCurrent) { item, offset in
                let sample = AdministrationTechnicalSample(item: item, isBook: library.kind == "books")
                let origins: [AdministrationAnalyticsCategoryItem.Origin] = sample.values.isEmpty ? [] : [.init(libraryID: library.id, offset: offset)]
                let row = origins.isEmpty ? nil : AdministrationAnalyticsCategoryItem(item: item, origins: [])
                if var previous = entries[item.id] {
                    // Overlapping folders can return the same item. A changing copy cannot certify a complete total.
                    guard previous.sample == sample else { throw MediaServerError.invalidResponse }
                    previous.origins.append(contentsOf: origins)
                    if previous.row == nil { previous.row = row }
                    entries[item.id] = previous
                    return
                }
                entries[item.id] = Entry(sample: sample, origins: origins, row: row)
                if !origins.isEmpty { orderedIDs.append(item.id) }
                for value in sample.values { totals[value.dimension, default: [:]][value.key, default: 0] += 1 }
            }
        }
        // A role or inventory change during the final page must also stop publication.
        _ = try await matchedTechnicalLibraries(for: surfaced, isCurrent: isCurrent)
        var matchingItems: [AdministrationLibraryInsights.Dimension: [String: [AdministrationAnalyticsCategoryItem]]] = [:]
        for id in orderedIDs {
            guard let entry = entries[id], var row = entry.row else { continue }
            row.origins = entry.origins
            for value in Set(entry.sample.values) { matchingItems[value.dimension, default: [:]][value.key, default: []].append(row) }
        }
        return AdministrationAllLibraryTechnicalProfile(counts: totals, matchingItems: matchingItems,
                                                        libraries: libraries, accountID: currentAccountID)
    }

    private func matchedTechnicalLibraries(for surfaced: [AdministrationLibraryAnalytics],
                                           isCurrent: @escaping CurrentScope) async throws -> [AdministrationLibraryAnalytics] {
        let expected = surfaced.filter { !$0.insightTypes.isEmpty }
        let actual = try await analyticsInventory(isCurrent: isCurrent).filter { !$0.insightTypes.isEmpty }
        let indexed = Dictionary(uniqueKeysWithValues: actual.map { ($0.id, $0) })
        let matches = expected.compactMap { library -> AdministrationLibraryAnalytics? in
            guard let fresh = indexed[library.id], fresh.id.utf8.elementsEqual(library.id.utf8), fresh.kind == library.kind else { return nil }
            return fresh
        }
        guard matches.count == expected.count, matches.count == actual.count,
              Set(matches.map(\.id)).count == actual.count else {
            throw AdministrationAnalyticsCategoryError.changed
        }
        return matches
    }

    private func enumerateAnalyticsItems(in library: AdministrationLibraryAnalytics,
                                         isCurrent: @escaping CurrentScope,
                                         consume: (AdministrationAnalyticsItem, Int) throws -> Void) async throws {
        let types = library.insightTypes
        var knownIDs: Set<String> = []
        var start = 0
        var expectedTotal: Int?
        repeat {
            let page = try await analyticsPage(for: library, startingAt: start, isCurrent: isCurrent)
            guard page.total >= start, expectedTotal == nil || expectedTotal == page.total,
                  page.items.count == min(AdministrationAnalyticsPage.size, page.total - start) else { throw MediaServerError.invalidResponse }
            for item in page.items {
                guard !item.id.isEmpty, types.contains(item.type), knownIDs.insert(item.id).inserted else {
                    throw MediaServerError.invalidResponse
                }
                try consume(item, start)
            }
            start += page.items.count
            expectedTotal = page.total
        } while start < (expectedTotal ?? 0)
    }

    func authorizeAnalyticsCategory(_ category: AdministrationAnalyticsCategory,
                                    isCurrent: @escaping CurrentScope = { true }) async throws {
        _ = try await analyticsCategoryLibraries(category, isCurrent: isCurrent)
    }

    func refreshAnalyticsCategory(_ category: AdministrationAnalyticsCategory,
                                  isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationAnalyticsCategory? {
        guard category.accountID == currentAccountID else { throw CancellationError() }
        switch category.scope {
        case .library(let library):
            let insights = try await libraryAnalyticsInsights(for: library, isCurrent: isCurrent)
            return insights.category(category.dimension, key: category.key)
        case .allLibraries(let libraries):
            let profile = try await allLibraryTechnicalProfile(for: libraries, isCurrent: isCurrent)
            return profile.category(category.dimension, key: category.key)
        }
    }

    func verifyAnalyticsEditorItem(_ item: AdministrationAnalyticsCategoryItem, in category: AdministrationAnalyticsCategory,
                                   isCurrent: @escaping CurrentScope = { true }) async throws {
        guard category.accountID == currentAccountID else { throw CancellationError() }
        guard category.items.contains(item), TitleMetadataDraft.canEdit(kind: providerKind, itemType: item.type, kidsMode: false)
        else { throw AdministrationAnalyticsCategoryError.changed }

        let key = AdministrationLibraryInsights.categoryKey(category.key)
        let libraries = try await analyticsCategoryLibraries(category, isCurrent: isCurrent)
        for origin in item.origins {
            guard let library = libraries.first(where: { $0.id.utf8.elementsEqual(origin.libraryID.utf8) }) else {
                throw AdministrationAnalyticsCategoryError.changed
            }
            let page = try await analyticsPage(for: library, startingAt: origin.offset, isCurrent: isCurrent)
            // Only pages that actually supplied the title to this snapshot can confirm its category membership.
            if page.total < origin.offset { continue }
            guard page.items.count == min(AdministrationAnalyticsPage.size, page.total - origin.offset) else {
                throw MediaServerError.invalidResponse
            }
            let matches = page.items.filter { $0.id.utf8.elementsEqual(item.id.utf8) }
            if matches.isEmpty { continue }
            guard matches.count == 1, let latest = matches.first, latest.type == item.type else {
                throw AdministrationAnalyticsCategoryError.changed
            }
            let values = latest.categoryValues(in: category.dimension, libraryKind: library.kind)
            guard values.contains(where: { AdministrationLibraryInsights.categoryKey($0) == key }) else {
                throw AdministrationAnalyticsCategoryError.changed
            }
            return
        }
        throw AdministrationAnalyticsCategoryError.changed
    }

    private func analyticsCategoryLibraries(_ category: AdministrationAnalyticsCategory,
                                            isCurrent: @escaping CurrentScope) async throws -> [AdministrationLibraryAnalytics] {
        guard category.accountID == currentAccountID else { throw CancellationError() }
        switch category.scope {
        case .library(let library):
            return [try await analyticsLibrary(library, isCurrent: isCurrent)]
        case .allLibraries(let libraries):
            return try await matchedTechnicalLibraries(for: libraries, isCurrent: isCurrent)
        }
    }

    private func analyticsLibrary(_ library: AdministrationLibraryAnalytics,
                                  isCurrent: @escaping CurrentScope) async throws -> AdministrationLibraryAnalytics {
        let inventory = try await analyticsInventory(isCurrent: isCurrent)
        guard let current = inventory.first(where: { $0.id.utf8.elementsEqual(library.id.utf8) && $0.kind == library.kind }),
              !current.insightTypes.isEmpty else { throw AdministrationAnalyticsCategoryError.changed }
        return current
    }

    private func analyticsPage(for library: AdministrationLibraryAnalytics, startingAt start: Int,
                               isCurrent: @escaping CurrentScope) async throws -> AdministrationAnalyticsPage {
        var fields = library.kind == "books" ? "Genres,People,Path,MediaSources" : "Genres,MediaSources"
        if isEmby { fields += ",ProductionYear,OfficialRating" }
        let data = try await administrationRequest(path: ["Items"], query: [
            URLQueryItem(name: "ParentId", value: library.id),
            URLQueryItem(name: "IncludeItemTypes", value: library.insightTypes.joined(separator: ",")),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "Fields", value: fields),
            URLQueryItem(name: "SortBy", value: "SortName"),
            URLQueryItem(name: "SortOrder", value: "Ascending"),
            URLQueryItem(name: "StartIndex", value: String(start)),
            URLQueryItem(name: "Limit", value: String(AdministrationAnalyticsPage.size)),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary"),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
        ], isCurrent: isCurrent)
        return try JSONDecoder().decode(AdministrationAnalyticsPage.self, from: data)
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

struct AdministrationAllLibraryTechnicalProfile: Sendable {
    let counts: [AdministrationLibraryInsights.Dimension: [String: Int]]
    fileprivate let matchingItems: [AdministrationLibraryInsights.Dimension: [String: [AdministrationAnalyticsCategoryItem]]]
    fileprivate let libraries: [AdministrationLibraryAnalytics]
    fileprivate let accountID: String

    func category(_ dimension: AdministrationLibraryInsights.Dimension, key: String) -> AdministrationAnalyticsCategory? {
        guard let items = matchingItems[dimension]?[key], !items.isEmpty else { return nil }
        return AdministrationAnalyticsCategory(dimension: dimension, key: key, items: items,
                                               scope: .allLibraries(libraries), accountID: accountID)
    }
}

private struct AdministrationTechnicalSample: Equatable {
    struct Value: Hashable {
        let dimension: AdministrationLibraryInsights.Dimension
        let key: String
    }

    let type: String
    let values: [Value]

    init(item: AdministrationAnalyticsItem, isBook: Bool) {
        type = item.type
        values = AdministrationLibraryInsights.Dimension.technical.flatMap { dimension in
            item.technicalValues(in: dimension, isBook: isBook).sorted().map { Value(dimension: dimension, key: $0) }
        }
    }
}

private struct AdministrationAnalyticsFolders: Decodable {
    let items: [AdministrationLibrary]
    private enum CodingKeys: String, CodingKey { case items = "Items" }
}

private struct AdministrationAnalyticsPage: Decodable {
    static let size = 300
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
                    } else {
                        NavigationLink { [isCurrent] in
                            AdministrationAllLibraryAnalyticsView(client: client, libraries: libraries,
                                                                 isCurrent: { @MainActor @Sendable in isCurrent() })
                        } label: {
                            Label("All Libraries", systemImage: "chart.bar")
                        }
                        .accessibilityIdentifier("admin.analytics.all.open")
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

private struct AdministrationAllLibraryAnalyticsView: View {
    let client: ServerAdministrationClient
    let libraries: [AdministrationLibraryAnalytics]
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var profile: AdministrationAllLibraryTechnicalProfile?
    @State private var issue: AdministrationAnalyticsIssue?
    @State private var revision = 0

    var body: some View {
        List {
            if isCurrent() {
                if let issue {
                    issue.content { revision += 1 }
                } else if let profile {
                    if profile.counts.isEmpty {
                        ContentUnavailableView("No Library Insights", systemImage: "chart.bar")
                    }
                    ForEach(AdministrationLibraryInsights.Dimension.technical) { dimension in
                        if let counts = profile.counts[dimension], !counts.isEmpty {
                            Section {
                                ForEach(counts.keys.sorted { lhs, rhs in
                                    if counts[lhs] != counts[rhs] { return (counts[lhs] ?? 0) > (counts[rhs] ?? 0) }
                                    return lhs.localizedStandardCompare(rhs) == .orderedAscending
                                }, id: \.self) { key in
                                    let count = (counts[key] ?? 0).formatted()
                                    Group {
                                        if let category = profile.category(dimension, key: key) {
                                            NavigationLink { [isCurrent] in
                                                AdministrationAnalyticsCategoryView(client: client, selection: category,
                                                                                   isCurrent: { @MainActor @Sendable in isCurrent() })
                                            } label: {
                                                LabeledContent(key, value: count)
                                            }
                                        } else {
                                            LabeledContent(key, value: count).accessibilityElement(children: .ignore)
                                        }
                                    }
                                    .accessibilityLabel(Text(key))
                                    .accessibilityValue(Text(count))
                                    .accessibilityIdentifier("admin.analytics.all.\(dimension.rawValue).\(key)")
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
        .navigationTitle("All Libraries")
        .toolbar {
            Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                .disabled(profile == nil && issue == nil)
        }
        .task(id: revision) { await load(revision) }
    }

    private func load(_ revision: Int) async {
        guard isCurrent() else { return }
        issue = nil
        profile = nil
        do {
            let result = try await client.allLibraryTechnicalProfile(for: libraries, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent(), self.revision == revision else { return }
            profile = result
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent(), self.revision == revision else { return }
            if case AdministrationAnalyticsCategoryError.changed = error { issue = .librariesChanged }
            else { issue = AdministrationAnalyticsIssue(error) }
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
                                        let count = (values[key] ?? 0).formatted()
                                        if let category = insights.category(dimension, key: key) {
                                            NavigationLink { [isCurrent] in
                                                AdministrationAnalyticsCategoryView(client: client, selection: category,
                                                                             isCurrent: { @MainActor @Sendable in isCurrent() })
                                            } label: {
                                                LabeledContent(key, value: count)
                                            }
                                            .accessibilityIdentifier(category.accessibilityID)
                                        } else {
                                            LabeledContent(key, value: count)
                                        }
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

private struct AdministrationAnalyticsCategoryView: View {
    let client: ServerAdministrationClient
    let selection: AdministrationAnalyticsCategory
    let isCurrent: ServerAdministrationClient.CurrentScope

    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var category: AdministrationAnalyticsCategory?
    @State private var loaded = false
    @State private var refreshing = false
    @State private var revision = 0
    @State private var issue: AdministrationAnalyticsIssue?
    @State private var noLongerMatches = false
    @State private var authorization: Task<Void, Never>?
    @State private var editing: AdministrationAnalyticsCategoryItem?

    var body: some View {
        List {
            if isCurrent() {
                if let issue {
                    issue.content { revision += 1 }
                } else if loaded {
                    if let category, !category.items.isEmpty {
                        Section {
                            ForEach(category.items) { item in
                                Button { open(item, in: category) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.name)
                                        let subtitle = [item.parentName, item.year.map(String.init)].compactMap { $0 }
                                            .joined(separator: " · ")
                                        if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                                    }
                                }
                                .disabled(authorization != nil || !kidsModePolicy.allows(.editLibrary))
                                .accessibilityIdentifier("admin.analytics.item.\(item.id)")
                            }
                        } header: {
                            Text(category.dimension.title)
                        }
                    } else {
                        ContentUnavailableView("No Matching Titles", systemImage: "film")
                    }
                } else {
                    ProgressView("Loading Titles…")
                }
            }
        }
        .navigationTitle(selection.key)
        .toolbar {
            Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
                .disabled(!loaded || authorization != nil)
        }
        .task(id: revision) { await load(revision) }
        .onDisappear { authorization?.cancel() }
        .alert("Title No Longer Matches", isPresented: $noLongerMatches) {
            Button("OK", role: .cancel) {}
            Button("Refresh", action: refresh)
        } message: {
            Text("Refresh the results to see the current matching titles.")
        }
        .sheet(item: $editing) { item in
            TitleMetadataEditorView(client: client, itemID: item.id, expectedType: item.type,
                                    isCurrent: { @MainActor @Sendable in
                                        isCurrent() && kidsModePolicy.allows(.editLibrary) && editing == item
                                    }, onSaved: {})
        }
    }

    private func refresh() {
        refreshing = true
        revision += 1
    }

    private func load(_ revision: Int) async {
        guard isCurrent(), !loaded || refreshing || issue != nil else { return }
        loaded = false
        if issue != .permission { issue = nil }
        do {
            let result: AdministrationAnalyticsCategory?
            if refreshing {
                result = try await client.refreshAnalyticsCategory(selection, isCurrent: isCurrent)
            } else {
                let existing = category ?? selection
                try await client.authorizeAnalyticsCategory(existing, isCurrent: isCurrent)
                result = existing
            }
            guard !Task.isCancelled, isCurrent(), self.revision == revision else { return }
            category = result
            refreshing = false
            issue = nil
            loaded = true
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent(), self.revision == revision else { return }
            if case AdministrationAnalyticsCategoryError.changed = error, case .allLibraries = selection.scope {
                issue = .librariesChanged
            } else {
                issue = AdministrationAnalyticsIssue(error)
            }
        }
    }

    private func open(_ item: AdministrationAnalyticsCategoryItem, in category: AdministrationAnalyticsCategory) {
        guard isCurrent(), kidsModePolicy.allows(.editLibrary), authorization == nil, editing == nil else { return }
        authorization = Task {
            defer { authorization = nil }
            do {
                try await client.verifyAnalyticsEditorItem(item, in: category, isCurrent: {
                    isCurrent() && kidsModePolicy.allows(.editLibrary)
                })
                guard !Task.isCancelled, isCurrent(), kidsModePolicy.allows(.editLibrary) else { return }
                editing = item
            } catch is CancellationError {
                return
            } catch AdministrationAnalyticsCategoryError.changed {
                guard !Task.isCancelled, isCurrent() else { return }
                noLongerMatches = true
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                issue = AdministrationAnalyticsIssue(error)
            }
        }
    }
}

private enum AdministrationAnalyticsIssue: Equatable {
    case permission, unavailable, librariesChanged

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
            case .librariesChanged:
                Label("Libraries Changed", systemImage: "rectangle.stack")
                Text("Return to Content Analytics and refresh the library list.").foregroundStyle(.secondary)
            }
            if self != .librariesChanged { Button("Retry", action: retry) }
        }
    }
}
