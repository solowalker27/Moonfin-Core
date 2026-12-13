import Foundation
import SwiftUI

enum AdministrationAnalyticsArtworkLayout: Equatable, Sendable {
    case landscape, square, poster

    var size: CGSize {
        switch self {
        case .landscape: CGSize(width: 80, height: 45)
        case .square: CGSize(width: 56, height: 56)
        case .poster: CGSize(width: 48, height: 72)
        }
    }
}

struct AdministrationAnalyticsArtwork: Equatable, Sendable {
    let ownerID: String
    let tag: String

    fileprivate init?(ownerID: String?, tag: String?) {
        guard let ownerID, !ownerID.isEmpty, ownerID.utf8.count <= 256,
              ownerID == ownerID.trimmingCharacters(in: .whitespacesAndNewlines),
              ownerID.rangeOfCharacter(from: .controlCharacters) == nil,
              !ownerID.contains("/"), !ownerID.contains("\\"), ![".", ".."].contains(ownerID),
              let tag, !tag.isEmpty, tag.utf8.count <= 512,
              tag == tag.trimmingCharacters(in: .whitespacesAndNewlines),
              tag.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        self.ownerID = ownerID
        self.tag = tag
    }
}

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

    static func allMediaTypeCounts(in libraries: [Self]) -> [AdministrationMediaMetric: Int] {
        var totals: [AdministrationMediaMetric: Int] = [:]
        for metric in AdministrationMediaMetric.allCases where metric != .collections {
            let eligible = libraries.filter { $0.metrics.contains(metric) }
            let known = eligible.compactMap { $0.counts[metric] }
            guard known.count == eligible.count else { continue }
            let total = known.reduce(0) { sum, count in
                let next = sum.addingReportingOverflow(count)
                return next.overflow ? Int.max : next.partialValue
            }
            if total > 0 { totals[metric] = total }
        }
        return totals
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

    fileprivate func insightTitle(_ dimension: AdministrationLibraryInsights.Dimension) -> LocalizedStringResource {
        guard dimension == .contributors else { return dimension.title }
        switch kind {
        case "music": return LocalizedStringResource("Artists")
        case "books": return "Authors"
        default: return dimension.title
        }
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
        var pageMetric: AdministrationMediaMetric? = nil
    }

    let id: String
    let name: String
    let year: Int?
    let parentName: String?
    let artwork: AdministrationAnalyticsArtwork?
    fileprivate let type: String
    fileprivate var position: Int
    fileprivate var origins: [Origin]

    var artworkLayout: AdministrationAnalyticsArtworkLayout {
        switch type {
        case "Episode", "Video", "MusicVideo", "Photo": .landscape
        case "Audio", "MusicAlbum", "AudioBook": .square
        default: .poster
        }
    }

    fileprivate init?(item: AdministrationAnalyticsItem, origins: [Origin], position: Int = 0) {
        guard let name = item.name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !item.id.isEmpty, item.id == item.id.trimmingCharacters(in: .whitespacesAndNewlines),
              !item.id.contains("/"), !item.id.contains("\\"), ![".", ".."].contains(item.id) else { return nil }
        id = item.id
        self.name = name
        year = item.year
        parentName = item.seriesName ?? item.albumArtist
        artwork = item.artwork
        type = item.type
        self.position = position
        self.origins = origins
    }

    fileprivate static func parentOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        let lhsGroup = lhs.parentName?.lowercased() ?? ""
        let rhsGroup = rhs.parentName?.lowercased() ?? ""
        return lhsGroup == rhsGroup ? lhs.position < rhs.position : lhsGroup < rhsGroup
    }
}

struct AdministrationAnalyticsCategory: Sendable {
    fileprivate enum Scope: Sendable {
        case library(AdministrationLibraryAnalytics)
        case allLibraries([AdministrationLibraryAnalytics])
        case allMediaTypes([AdministrationLibraryAnalytics], retained: [String: [AdministrationAnalyticsCategoryItem]])

        var isAggregate: Bool {
            switch self {
            case .library: false
            case .allLibraries, .allMediaTypes: true
            }
        }
    }

    fileprivate enum Match: Sendable {
        case values(Set<String>)
        case allDated
        case mediaType(AdministrationMediaMetric, usesInsightPages: Bool)
    }

    let dimension: AdministrationLibraryInsights.Dimension
    let key: String
    let items: [AdministrationAnalyticsCategoryItem]
    fileprivate let match: Match
    fileprivate let scope: Scope
    fileprivate let accountID: String

    fileprivate var title: LocalizedStringResource {
        if case .library(let library) = scope { return library.insightTitle(dimension) }
        return dimension.title
    }

    var accessibilityID: String {
        let kind = dimension == .videoCodecs ? "codec" : dimension.rawValue
        return "admin.analytics.\(kind).\(key)"
    }

    fileprivate var mediaMetric: AdministrationMediaMetric? {
        if case .mediaType(let metric, _) = match { return metric }
        return nil
    }

    fileprivate var pageMetric: AdministrationMediaMetric? {
        if case .mediaType(let metric, usesInsightPages: false) = match { return metric }
        return nil
    }

    fileprivate func matches(_ item: AdministrationAnalyticsItem, libraryKind: String) -> Bool {
        switch match {
        case .values(let keys):
            return item.categoryValues(in: dimension, libraryKind: libraryKind)
                .contains { keys.contains(AdministrationLibraryInsights.categoryKey($0)) }
        case .allDated:
            return dimension == .years && (item.year ?? 0) > 0
        case .mediaType(let metric, _):
            return item.type == metric.itemType
        }
    }
}

struct AdministrationAnalyticsGroup: Identifiable, Sendable {
    let label: String
    let count: Int
    let category: AdministrationAnalyticsCategory?
    var id: String { label }
}

enum AdministrationAnalyticsCategoryError: Error { case changed }

struct AdministrationLibraryInsights: Sendable {
    enum Dimension: String, CaseIterable, Hashable, Identifiable, Sendable {
        case genres, contributors, years, ratings, runtimes, containers, videoCodecs, audioCodecs, mediaTypes

        fileprivate static let technical: [Self] = [.containers, .videoCodecs, .audioCodecs]
        fileprivate static let libraryCategories: [Self] = [.genres, .contributors, .ratings, .years, .runtimes] + technical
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
            case .mediaTypes: "Library Counts"
            }
        }
    }

    private(set) var details: [Dimension: [String: Int]] = [:]
    private var spellings: [Dimension: [String: String]] = [:]
    private var matchingItems: [Dimension: [String: [AdministrationAnalyticsCategoryItem]]] = [:]
    private var itemsByType: [String: [AdministrationAnalyticsCategoryItem]] = [:]
    private let library: AdministrationLibraryAnalytics
    private let accountID: String

    fileprivate init(library: AdministrationLibraryAnalytics, accountID: String) {
        self.library = library
        self.accountID = accountID
    }

    func mediaTypeCategory(_ metric: AdministrationMediaMetric) -> AdministrationAnalyticsCategory? {
        guard library.insightTypes.contains(metric.itemType) else { return nil }
        let items = (itemsByType[metric.itemType] ?? []).sorted(by: AdministrationAnalyticsCategoryItem.parentOrder)
        return AdministrationAnalyticsCategory(dimension: .mediaTypes, key: String(localized: metric.title), items: items,
                                               match: .mediaType(metric, usesInsightPages: true),
                                               scope: .library(library), accountID: accountID)
    }

    func category(_ dimension: Dimension, key: String) -> AdministrationAnalyticsCategory? {
        let normalized = Self.categoryKey(key)
        guard let label = spellings[dimension]?[normalized] else { return nil }
        return category(dimension, label: label, match: .values([normalized]))
    }

    fileprivate func category(_ dimension: Dimension, label: String,
                              match: AdministrationAnalyticsCategory.Match) -> AdministrationAnalyticsCategory? {
        guard let indexed = matchingItems[dimension] else { return nil }
        let items: [AdministrationAnalyticsCategoryItem]
        switch match {
        case .values(let keys): items = keys.flatMap { indexed[$0] ?? [] }
        case .allDated: items = dimension == .years ? indexed.values.flatMap { $0 } : []
        case .mediaType: return nil
        }
        guard !items.isEmpty else { return nil }
        let ordered: [AdministrationAnalyticsCategoryItem]
        if dimension == .years || dimension == .runtimes || dimension == .contributors {
            ordered = items.sorted { lhs, rhs in
                if dimension == .years, lhs.year != rhs.year { return (lhs.year ?? 0) > (rhs.year ?? 0) }
                return AdministrationAnalyticsCategoryItem.parentOrder(lhs, rhs)
            }
        } else {
            ordered = items
        }
        return AdministrationAnalyticsCategory(dimension: dimension, key: label, items: ordered, match: match,
                                               scope: .library(library), accountID: accountID)
    }

    var releaseYearGroups: [AdministrationAnalyticsGroup] {
        guard let counts = details[.years] else { return [] }
        let years = counts.keys.compactMap(Int.init).sorted()
        guard let first = years.first, let last = years.last else { return [] }
        let span = first == last ? String(first) : "\(first)-\(last)"
        var groups = [AdministrationAnalyticsGroup(label: span, count: counts.values.reduce(0, +),
                                                   category: category(.years, label: span, match: .allDated))]
        let byDecade = Dictionary(grouping: years) { $0 / 10 * 10 }
        let decades = byDecade.keys.sorted()
        let maximumGroups = 6
        let folded = decades.count > maximumGroups ? decades.count - maximumGroups + 1 : 0

        if folded > 0 {
            let oldest = decades.prefix(folded).flatMap { byDecade[$0] ?? [] }.map(String.init)
            groups.append(group(.years, label: "\(first)-\(decades[folded] - 1)", keys: oldest, counts: counts))
        }
        for decade in decades.dropFirst(folded) {
            let keys = (byDecade[decade] ?? []).map(String.init)
            groups.append(group(.years, label: "\(decade)s", keys: keys, counts: counts))
        }
        return groups
    }

    var runtimeGroups: [AdministrationAnalyticsGroup] {
        guard let counts = details[.runtimes] else { return [] }
        let belowHour = ["<15m", "15–29m", "30–44m", "45–59m"]
        let ordered = belowHour + ["60–89m", "90–119m", "120m+"]
        let present = belowHour.filter { counts[$0] != nil }
        var groups: [AdministrationAnalyticsGroup] = []
        if !present.isEmpty { groups.append(group(.runtimes, label: "<60m", keys: present, counts: counts)) }
        for key in ordered where counts[key] != nil {
            groups.append(group(.runtimes, label: key, keys: [key], counts: counts))
        }
        return groups
    }

    private func group(_ dimension: Dimension, label: String, keys: [String], counts: [String: Int]) -> AdministrationAnalyticsGroup {
        let match = AdministrationAnalyticsCategory.Match.values(Set(keys.map(Self.categoryKey)))
        return AdministrationAnalyticsGroup(label: label, count: keys.reduce(0) { $0 + (counts[$1] ?? 0) },
                                           category: category(dimension, label: label, match: match))
    }

    fileprivate mutating func add(_ item: AdministrationAnalyticsItem, offset: Int, position: Int) {
        let kind = library.kind
        let row = AdministrationAnalyticsCategoryItem(item: item, origins: [.init(libraryID: library.id, offset: offset)],
                                                      position: position)
        if let row { itemsByType[item.type, default: []].append(row) }
        for dimension in Dimension.libraryCategories {
            let values = item.categoryValues(in: dimension, libraryKind: kind)
            add(values, to: dimension, oncePerItem: dimension == .genres || dimension == .contributors)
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

    fileprivate static func runtime(_ ticks: Int64) -> String {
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
    private struct ImageTags: Decodable {
        let primary: String?
        private enum CodingKeys: String, CodingKey { case primary = "Primary" }
    }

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
    let artwork: AdministrationAnalyticsArtwork?

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        type = try fields.decode(String.self, forKey: .type)
        name = try fields.decodeIfPresent(String.self, forKey: .name)
        seriesName = try fields.decodeIfPresent(String.self, forKey: .seriesName)
        albumArtist = try fields.decodeIfPresent(String.self, forKey: .albumArtist)
        year = try fields.decodeIfPresent(Int.self, forKey: .year)
        rating = try fields.decodeIfPresent(String.self, forKey: .rating)
        ticks = try fields.decodeIfPresent(Int64.self, forKey: .ticks)
        genres = try fields.decodeIfPresent([String].self, forKey: .genres)
        artists = try fields.decodeIfPresent([String].self, forKey: .artists)
        albumArtists = try fields.decodeIfPresent([Person].self, forKey: .albumArtists)
        people = try fields.decodeIfPresent([Person].self, forKey: .people)
        path = try fields.decodeIfPresent(String.self, forKey: .path)
        container = try fields.decodeIfPresent(String.self, forKey: .container)
        sources = try fields.decodeIfPresent([Source].self, forKey: .sources)
        let primary = (try? fields.decodeIfPresent(ImageTags.self, forKey: .imageTags))?.primary
        if let own = AdministrationAnalyticsArtwork(ownerID: id, tag: primary) {
            artwork = own
        } else {
            switch type {
            case "Episode", "Season":
                artwork = AdministrationAnalyticsArtwork(ownerID: try? fields.decodeIfPresent(String.self, forKey: .seriesID),
                                                         tag: try? fields.decodeIfPresent(String.self, forKey: .seriesPrimaryTag))
            case "Audio", "AudioBook":
                artwork = AdministrationAnalyticsArtwork(ownerID: try? fields.decodeIfPresent(String.self, forKey: .albumID),
                                                         tag: try? fields.decodeIfPresent(String.self, forKey: .albumPrimaryTag))
            default:
                artwork = nil
            }
        }
    }

    func categoryValues(in dimension: AdministrationLibraryInsights.Dimension, libraryKind: String) -> [String] {
        switch dimension {
        case .genres:
            return genres ?? []
        case .contributors:
            if libraryKind == "music" {
                return (artists ?? []) + (albumArtists ?? []).compactMap(\.name)
            }
            guard libraryKind == "books" else { return [] }
            return (people ?? []).compactMap { person in
                guard let role = person.type?.lowercased(), ["writer", "author"].contains(role) else { return nil }
                return person.name
            }
        case .ratings:
            guard libraryKind == "movies" || libraryKind == "tvshows", let rating else { return [] }
            return [rating.uppercased()]
        case .years:
            guard let year, year > 0 else { return [] }
            return [String(year)]
        case .runtimes:
            guard libraryKind == "movies" || libraryKind == "tvshows", let ticks, ticks > 0 else { return [] }
            return [AdministrationLibraryInsights.runtime(ticks)]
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
        case imageTags = "ImageTags", seriesID = "SeriesId", seriesPrimaryTag = "SeriesPrimaryImageTag"
        case albumID = "AlbumId", albumPrimaryTag = "AlbumPrimaryImageTag"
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
        var position = 0
        try await enumerateAnalyticsItems(in: current, isCurrent: isCurrent) { item, start in
            result.add(item, offset: start, position: position)
            position += 1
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

        let libraries = try await matchedAnalyticsLibraries(for: surfaced, isCurrent: isCurrent)
        var totals: [AdministrationLibraryInsights.Dimension: [String: Int]] = [:]
        var entries: [String: Entry] = [:]
        var orderedIDs: [String] = []
        var typesByLibrary: [String: [String: [AdministrationAnalyticsCategoryItem]]] = [:]
        for library in libraries {
            var types: [String: [AdministrationAnalyticsCategoryItem]] = [:]
            var position = 0
            try await enumerateAnalyticsItems(in: library, isCurrent: isCurrent) { item, offset in
                let origin = AdministrationAnalyticsCategoryItem.Origin(libraryID: library.id, offset: offset)
                let row = AdministrationAnalyticsCategoryItem(item: item, origins: [origin], position: position)
                position += 1
                if let row { types[item.type, default: []].append(row) }
                let sample = AdministrationTechnicalSample(item: item, isBook: library.kind == "books")
                let origins = sample.values.isEmpty ? [] : [origin]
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
            typesByLibrary[library.id] = types
        }
        // A role or inventory change during the final page must also stop publication.
        _ = try await matchedAnalyticsLibraries(for: surfaced, isCurrent: isCurrent)
        var matchingItems: [AdministrationLibraryInsights.Dimension: [String: [AdministrationAnalyticsCategoryItem]]] = [:]
        for id in orderedIDs {
            guard let entry = entries[id], var row = entry.row else { continue }
            row.origins = entry.origins
            for value in Set(entry.sample.values) { matchingItems[value.dimension, default: [:]][value.key, default: []].append(row) }
        }
        return AdministrationAllLibraryTechnicalProfile(counts: totals, matchingItems: matchingItems,
                                                        libraries: libraries, accountID: currentAccountID,
                                                        typesByLibrary: typesByLibrary)
    }

    private func matchedAnalyticsLibraries(for surfaced: [AdministrationLibraryAnalytics], metric: AdministrationMediaMetric? = nil,
                                           isCurrent: @escaping CurrentScope) async throws -> [AdministrationLibraryAnalytics] {
        func includes(_ library: AdministrationLibraryAnalytics) -> Bool {
            if let metric { return library.metrics.contains(metric) }
            return !library.insightTypes.isEmpty
        }
        let expected = surfaced.filter(includes)
        let actual = try await analyticsInventory(isCurrent: isCurrent).filter(includes)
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

    private func enumerateAnalyticsItems(in library: AdministrationLibraryAnalytics, metric: AdministrationMediaMetric? = nil,
                                         isCurrent: @escaping CurrentScope,
                                         consume: (AdministrationAnalyticsItem, Int) throws -> Void) async throws {
        let types = metric.map { [$0.itemType] } ?? library.insightTypes
        var knownIDs: Set<String> = []
        var start = 0
        var expectedTotal: Int?
        repeat {
            let page = try await analyticsPage(for: library, startingAt: start, metric: metric, isCurrent: isCurrent)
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

    func mediaTypeSelection(_ metric: AdministrationMediaMetric, in library: AdministrationLibraryAnalytics) -> AdministrationAnalyticsCategory {
        AdministrationAnalyticsCategory(dimension: .mediaTypes, key: String(localized: metric.title), items: [],
                                        match: .mediaType(metric, usesInsightPages: false), scope: .library(library),
                                        accountID: currentAccountID)
    }

    func allLibraryMediaTypeSelection(_ metric: AdministrationMediaMetric, in libraries: [AdministrationLibraryAnalytics],
                                     retaining profile: AdministrationAllLibraryTechnicalProfile?) -> AdministrationAnalyticsCategory {
        var retained: [String: [AdministrationAnalyticsCategoryItem]] = [:]
        if let profile, profile.accountID == currentAccountID {
            for library in libraries where profile.libraries.contains(where: { $0.kind == library.kind && $0.id.utf8.elementsEqual(library.id.utf8) }) {
                retained[library.id] = profile.typesByLibrary[library.id]?[metric.itemType] ?? []
            }
        }
        return AdministrationAnalyticsCategory(dimension: .mediaTypes, key: String(localized: metric.title), items: [],
                                               match: .mediaType(metric, usesInsightPages: false),
                                               scope: .allMediaTypes(libraries, retained: retained), accountID: currentAccountID)
    }

    private func readMediaTypeCategory(_ metric: AdministrationMediaMetric, in library: AdministrationLibraryAnalytics,
                                       isCurrent: @escaping CurrentScope) async throws -> AdministrationAnalyticsCategory {
        let current = try await analyticsLibrary(library, metric: metric, isCurrent: isCurrent)
        let items = try await readMediaTypeRows(metric, in: current, usesInsightPages: false, isCurrent: isCurrent)
        return AdministrationAnalyticsCategory(dimension: .mediaTypes, key: String(localized: metric.title),
                                               items: items.sorted(by: AdministrationAnalyticsCategoryItem.parentOrder),
                                               match: .mediaType(metric, usesInsightPages: false), scope: .library(current),
                                               accountID: currentAccountID)
    }

    private func readMediaTypeRows(_ metric: AdministrationMediaMetric, in library: AdministrationLibraryAnalytics,
                                   usesInsightPages: Bool, isCurrent: @escaping CurrentScope) async throws -> [AdministrationAnalyticsCategoryItem] {
        let pageMetric = usesInsightPages ? nil : metric
        var items: [AdministrationAnalyticsCategoryItem] = []
        var position = 0
        try await enumerateAnalyticsItems(in: library, metric: pageMetric, isCurrent: isCurrent) { item, offset in
            let origin = AdministrationAnalyticsCategoryItem.Origin(libraryID: library.id, offset: offset, pageMetric: pageMetric)
            if item.type == metric.itemType,
               let row = AdministrationAnalyticsCategoryItem(item: item, origins: [origin], position: position) {
                items.append(row)
            }
            position += 1
        }
        return items
    }

    private func readAllMediaTypes(_ metric: AdministrationMediaMetric, in surfaced: [AdministrationLibraryAnalytics],
                                   retained: [String: [AdministrationAnalyticsCategoryItem]], retainingPages: Bool,
                                   isCurrent: @escaping CurrentScope) async throws -> [AdministrationAnalyticsCategoryItem] {
        let libraries = try await matchedAnalyticsLibraries(for: surfaced, metric: metric, isCurrent: isCurrent)
        var items: [AdministrationAnalyticsCategoryItem] = []
        var positions: [Data: Int] = [:]
        for library in libraries {
            let cached = retained[library.id]
            let rows: [AdministrationAnalyticsCategoryItem]
            if retainingPages, let cached {
                rows = cached
            } else {
                rows = try await readMediaTypeRows(metric, in: library, usesInsightPages: cached != nil, isCurrent: isCurrent)
            }
            for var row in rows {
                let identity = Data(row.id.utf8)
                if let position = positions[identity] {
                    items[position].origins.append(contentsOf: row.origins)
                } else {
                    positions[identity] = items.count
                    row.position = items.count
                    items.append(row)
                }
            }
        }
        _ = try await matchedAnalyticsLibraries(for: surfaced, metric: metric, isCurrent: isCurrent)
        return items.sorted(by: AdministrationAnalyticsCategoryItem.parentOrder)
    }

    func authorizeAnalyticsCategory(_ category: AdministrationAnalyticsCategory,
                                    isCurrent: @escaping CurrentScope = { true }) async throws {
        _ = try await analyticsCategoryLibraries(category, isCurrent: isCurrent)
    }

    func refreshAnalyticsCategory(_ category: AdministrationAnalyticsCategory, retainingPages: Bool = false,
                                  isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationAnalyticsCategory? {
        guard category.accountID == currentAccountID else { throw CancellationError() }
        switch category.scope {
        case .library(let library):
            if let metric = category.pageMetric {
                return try await readMediaTypeCategory(metric, in: library, isCurrent: isCurrent)
            }
            let insights = try await libraryAnalyticsInsights(for: library, isCurrent: isCurrent)
            if let metric = category.mediaMetric { return insights.mediaTypeCategory(metric) }
            return insights.category(category.dimension, label: category.key, match: category.match)
        case .allLibraries(let libraries):
            let profile = try await allLibraryTechnicalProfile(for: libraries, isCurrent: isCurrent)
            return profile.category(category.dimension, key: category.key)
        case .allMediaTypes(let libraries, let retained):
            guard let metric = category.mediaMetric else { throw AdministrationAnalyticsCategoryError.changed }
            let items = try await readAllMediaTypes(metric, in: libraries, retained: retained, retainingPages: retainingPages, isCurrent: isCurrent)
            return AdministrationAnalyticsCategory(dimension: category.dimension, key: category.key, items: items,
                                                   match: category.match, scope: category.scope, accountID: currentAccountID)
        }
    }

    func verifyAnalyticsEditorItem(_ item: AdministrationAnalyticsCategoryItem, in category: AdministrationAnalyticsCategory,
                                   isCurrent: @escaping CurrentScope = { true }) async throws {
        guard category.accountID == currentAccountID else { throw CancellationError() }
        guard category.items.contains(item), TitleMetadataDraft.canEdit(kind: providerKind, itemType: item.type, kidsMode: false)
        else { throw AdministrationAnalyticsCategoryError.changed }

        let libraries = try await analyticsCategoryLibraries(category, isCurrent: isCurrent)
        for origin in item.origins {
            guard let library = libraries.first(where: { $0.id.utf8.elementsEqual(origin.libraryID.utf8) }) else {
                throw AdministrationAnalyticsCategoryError.changed
            }
            let page = try await analyticsPage(for: library, startingAt: origin.offset, metric: origin.pageMetric, isCurrent: isCurrent)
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
            guard category.matches(latest, libraryKind: library.kind) else {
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
            return [try await analyticsLibrary(library, metric: category.mediaMetric, isCurrent: isCurrent)]
        case .allLibraries(let libraries):
            return try await matchedAnalyticsLibraries(for: libraries, isCurrent: isCurrent)
        case .allMediaTypes(let libraries, _):
            guard let metric = category.mediaMetric else { throw AdministrationAnalyticsCategoryError.changed }
            return try await matchedAnalyticsLibraries(for: libraries, metric: metric, isCurrent: isCurrent)
        }
    }

    private func analyticsLibrary(_ library: AdministrationLibraryAnalytics, metric: AdministrationMediaMetric? = nil,
                                  isCurrent: @escaping CurrentScope) async throws -> AdministrationLibraryAnalytics {
        let inventory = try await analyticsInventory(isCurrent: isCurrent)
        guard let current = inventory.first(where: { $0.id.utf8.elementsEqual(library.id.utf8) && $0.kind == library.kind }),
              metric.map({ current.metrics.contains($0) }) ?? !current.insightTypes.isEmpty else {
            throw AdministrationAnalyticsCategoryError.changed
        }
        return current
    }

    private func analyticsPage(for library: AdministrationLibraryAnalytics, startingAt start: Int,
                               metric: AdministrationMediaMetric? = nil,
                               isCurrent: @escaping CurrentScope) async throws -> AdministrationAnalyticsPage {
        let types = metric.map { [$0.itemType] } ?? library.insightTypes
        var query = [
            URLQueryItem(name: "ParentId", value: library.id),
            URLQueryItem(name: "IncludeItemTypes", value: types.joined(separator: ",")),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "SortBy", value: "SortName"),
            URLQueryItem(name: "SortOrder", value: "Ascending"),
            URLQueryItem(name: "StartIndex", value: String(start)),
            URLQueryItem(name: "Limit", value: String(AdministrationAnalyticsPage.size)),
            URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
            URLQueryItem(name: "EnableImageTypes", value: "Primary"),
            URLQueryItem(name: "ImageTypeLimit", value: "1"),
        ]
        if metric == nil {
            var fields = library.kind == "books" ? "Genres,People,Path,MediaSources" : "Genres,MediaSources"
            if isEmby { fields += ",ProductionYear,OfficialRating" }
            query.append(URLQueryItem(name: "Fields", value: fields))
        }
        let data = try await administrationRequest(path: ["Items"], query: query, isCurrent: isCurrent)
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
    fileprivate let typesByLibrary: [String: [String: [AdministrationAnalyticsCategoryItem]]]

    func category(_ dimension: AdministrationLibraryInsights.Dimension, key: String) -> AdministrationAnalyticsCategory? {
        guard let items = matchingItems[dimension]?[key], !items.isEmpty else { return nil }
        return AdministrationAnalyticsCategory(dimension: dimension, key: key, items: items,
                                               match: .values([AdministrationLibraryInsights.categoryKey(key)]),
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

    private var mediaTypes: [AdministrationMediaMetric: Int] {
        AdministrationLibraryAnalytics.allMediaTypeCounts(in: libraries)
    }

    var body: some View {
        List {
            if isCurrent() {
                if (profile != nil || issue == .unavailable), !mediaTypes.isEmpty {
                    Section("Library Counts") {
                        ForEach(AdministrationMediaMetric.allCases) { metric in
                            if let count = mediaTypes[metric]?.formatted() {
                                NavigationLink { [isCurrent] in
                                    let selection = client.allLibraryMediaTypeSelection(metric, in: libraries, retaining: profile)
                                    AdministrationAnalyticsCategoryView(client: client, selection: selection,
                                                                       isCurrent: { @MainActor @Sendable in isCurrent() })
                                } label: {
                                    LabeledContent { Text(count).monospacedDigit() } label: { Text(metric.title) }
                                }
                                .accessibilityLabel(Text(metric.title))
                                .accessibilityValue(Text(count))
                                .accessibilityIdentifier("admin.analytics.all.mediaTypes.\(metric.rawValue)")
                            }
                        }
                    }
                }
                if let issue {
                    issue.content { revision += 1 }
                } else if let profile {
                    if profile.counts.isEmpty, mediaTypes.isEmpty {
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
                            Group {
                                if let count {
                                    let category = insights?.mediaTypeCategory(metric) ?? client.mediaTypeSelection(metric, in: library)
                                    NavigationLink { [isCurrent] in
                                        AdministrationAnalyticsCategoryView(client: client, selection: category,
                                                                             isCurrent: { @MainActor @Sendable in isCurrent() })
                                    } label: {
                                        LabeledContent {
                                            Text(count).monospacedDigit()
                                        } label: {
                                            Text(metric.title)
                                        }
                                    }
                                } else {
                                    LabeledContent {
                                        Text("Unavailable")
                                    } label: {
                                        Text(metric.title)
                                    }
                                    .accessibilityElement(children: .ignore)
                                }
                            }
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
                                    switch dimension {
                                    case .years:
                                        ForEach(insights.releaseYearGroups) { group in
                                            insightRow(group.label, count: group.count, category: group.category)
                                        }
                                    case .runtimes:
                                        ForEach(insights.runtimeGroups) { group in
                                            insightRow(group.label, count: group.count, category: group.category)
                                        }
                                    default:
                                        ForEach(values.keys.sorted { lhs, rhs in
                                            if values[lhs] != values[rhs] { return (values[lhs] ?? 0) > (values[rhs] ?? 0) }
                                            return lhs.localizedStandardCompare(rhs) == .orderedAscending
                                        }, id: \.self) { key in
                                            insightRow(key, count: values[key] ?? 0, category: insights.category(dimension, key: key))
                                        }
                                    }
                                } header: {
                                    Text(library.insightTitle(dimension))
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

    @ViewBuilder
    private func insightRow(_ label: String, count: Int, category: AdministrationAnalyticsCategory?) -> some View {
        if let category {
            NavigationLink { [isCurrent] in
                AdministrationAnalyticsCategoryView(client: client, selection: category,
                                                     isCurrent: { @MainActor @Sendable in isCurrent() })
            } label: {
                LabeledContent(label, value: count.formatted())
            }
            .accessibilityIdentifier(category.accessibilityID)
        } else {
            LabeledContent(label, value: count.formatted())
        }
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
                                if TitleMetadataDraft.canEdit(kind: client.providerKind, itemType: item.type,
                                                              kidsMode: !kidsModePolicy.allows(.editLibrary)) {
                                    Button { open(item, in: category) } label: { itemLabel(item, in: category) }
                                        .disabled(authorization != nil)
                                        .accessibilityIdentifier("admin.analytics.item.\(item.id)")
                                } else {
                                    itemLabel(item, in: category).accessibilityIdentifier("admin.analytics.item.\(item.id)")
                                }
                            }
                        } header: {
                            if category.mediaMetric == nil { Text(category.title) }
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

    private func itemLabel(_ item: AdministrationAnalyticsCategoryItem, in category: AdministrationAnalyticsCategory) -> some View {
        let artworkRevision = revision
        let artworkScope: ServerAdministrationClient.CurrentScope = {
            isCurrent() && issue == nil && revision == artworkRevision && category.accountID == client.currentAccountID
        }
        return HStack(spacing: 12) {
            AdministrationAnalyticsArtworkView(client: client, item: item, isCurrent: artworkScope) {
                if artworkScope() { issue = .permission }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                let subtitle = [item.parentName, item.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
                if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
            }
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
            if refreshing || (category == nil && selection.pageMetric != nil) {
                result = try await client.refreshAnalyticsCategory(selection, retainingPages: !refreshing, isCurrent: isCurrent)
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
            if case AdministrationAnalyticsCategoryError.changed = error, selection.scope.isAggregate {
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

private struct AdministrationAnalyticsArtworkView: View {
    let client: ServerAdministrationClient
    let item: AdministrationAnalyticsCategoryItem
    let isCurrent: ServerAdministrationClient.CurrentScope
    let accessDenied: () -> Void
    @State private var image: CGImage?

    var body: some View {
        let size = item.artworkLayout.size
        Color.clear
            .frame(width: size.width, height: size.height)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.quaternary)
                }
            }
            .clipShape(.rect(cornerRadius: 6))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel(image == nil ? Text("No Artwork") : Text("Artwork"))
            .accessibilityIdentifier(image == nil ? "admin.analytics.artwork.placeholder.\(item.id)" : "admin.analytics.artwork.\(item.id)")
            .accessibilityValue(image.map { Text("\($0.width) by \($0.height) pixels") } ?? Text(""))
            .task(id: item.artwork) { await load() }
    }

    private func load() async {
        image = nil
        guard let artwork = item.artwork, isCurrent() else { return }
        do {
            let picture = try await client.analyticsArtwork(artwork, layout: item.artworkLayout, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            image = picture
        } catch MediaServerError.http(let status) where status == 401 || status == 403 {
            if !Task.isCancelled, isCurrent() { accessDenied() }
        } catch {}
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
