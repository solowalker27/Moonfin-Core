import Foundation

struct LibraryPosterPresentation: Codable, Equatable {
    var hidesWatchProgress = false
    var hidesUnwatchedCount = false

    func progress(for item: MediaItem) -> Double? {
        guard !hidesWatchProgress, ["Movie", "Series"].contains(item.type), item.userData?.played != true else { return nil }
        if let percentage = item.userData?.playedPercentage, percentage.isFinite, percentage > 0, percentage <= 100 {
            return percentage / 100
        }
        if item.progress > 0 { return item.progress }
        return (item.userData?.positionTicks ?? 0) > 0 ? 0.03 : nil
    }

    func unwatchedCount(for item: MediaItem) -> Int? {
        guard !hidesUnwatchedCount, item.type == "Series", item.userData?.played != true,
              let count = item.userData?.unplayedItemCount, count > 0 else { return nil }
        return count
    }
}

struct LibraryPosterPreferences {
    static let storageKey = "libraryPosterPresentationByViewer"

    private var values: [String: LibraryPosterPresentation]

    init(data: Data) {
        values = (try? JSONDecoder().decode([String: LibraryPosterPresentation].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(values)) ?? Data() }

    func presentation(for accountID: String) -> LibraryPosterPresentation { values[accountID] ?? .init() }

    mutating func set(_ presentation: LibraryPosterPresentation, for accountID: String) {
        values[accountID] = presentation == LibraryPosterPresentation() ? nil : presentation
    }
}

struct LibraryCollectionGroupingDefaults {
    static let storageKey = "libraryCollectionGroupingDefaults"

    private var values: [String: Bool]

    init(data: Data = Data()) {
        values = (try? JSONDecoder().decode([String: Bool].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(values)) ?? Data() }

    func isEnabled(for accountID: String) -> Bool { values[accountID] == true }

    mutating func setEnabled(_ enabled: Bool, for accountID: String) {
        values[accountID] = enabled ? true : nil
    }
}

struct LibraryBrowsingPreferences {
    static let storageKey = "libraryBrowsingPreferences"

    enum Layout: String, CaseIterable, Codable, Identifiable {
        case grid = "Grid"
        case list = "List"
        var id: Self { self }
    }

    enum Grouping: String {
        case none, decade, parentalRating, genres, studio
    }

    enum FolderOrder: String, Codable {
        case directoriesFirst
        case selectedSort
    }

    struct Scope: Codable, Hashable {
        let accountID: String
        let libraryID: String?
        let genreID: String?
        var restricted = false
        var studioID: String?
    }

    struct Options: Equatable {
        var sort: LibrarySort
        var filters: LibraryBrowseFilters
        var layout: Layout
        var showsAlphabet = false
        var siloFacets = SiloLibraryFacetSelection()
        var folderView: Bool?
        var folderOrder: FolderOrder?
        var grouping: Grouping = .none
        var collectionGroupingOverride: Bool?

        var filter: LibraryFilter {
            get { filters.legacy }
            set { filters = LibraryBrowseFilters(legacy: newValue) }
        }
    }

    private struct Saved: Codable {
        let sort: String
        let filter: String
        let layout: Layout
        let filters: LibraryBrowseFilters?
        let showsAlphabet: Bool?
        let siloFacets: SiloLibraryFacetSelection?
        let folderView: Bool?
        let folderOrder: FolderOrder?
        let groupsByDecade: Bool?
        let grouping: String?
        let groupsItemsIntoCollections: Bool?
    }

    private var libraryOptions: [String: Saved]

    init(data: Data = Data()) {
        libraryOptions = (try? JSONDecoder().decode([String: Saved].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(libraryOptions)) ?? Data() }

    func options(scope: Scope, initialFilter: LibraryFilter) -> Options {
        let saved = key(scope).flatMap { libraryOptions[$0] }
        let sort = saved.flatMap { LibrarySort(rawValue: $0.sort) } ?? .title
        let filter = saved.flatMap { LibraryFilter(rawValue: $0.filter) } ?? initialFilter
        var filters = saved?.filters ?? LibraryBrowseFilters(legacy: filter)
        if initialFilter == .favorite { filters.favoritesOnly = true }
        return Options(sort: sort, filters: filters, layout: saved?.layout ?? .grid,
                       showsAlphabet: saved?.showsAlphabet ?? false, siloFacets: saved?.siloFacets ?? .init(),
                       folderView: saved?.folderView, folderOrder: saved?.folderOrder,
                       grouping: saved?.grouping.flatMap(Grouping.init(rawValue:))
                           ?? (saved?.groupsByDecade == true ? .decade : .none),
                       collectionGroupingOverride: saved?.groupsItemsIntoCollections)
    }

    mutating func save(_ options: Options, scope: Scope) {
        guard let name = key(scope) else { return }
        libraryOptions[name] = Saved(sort: options.sort.rawValue, filter: options.filter.rawValue,
                                     layout: options.layout, filters: options.filters,
                                     showsAlphabet: options.showsAlphabet,
                                     siloFacets: options.siloFacets.isEmpty ? nil : options.siloFacets,
                                     folderView: options.folderView, folderOrder: options.folderOrder,
                                     groupsByDecade: options.grouping == .decade ? true : nil,
                                     grouping: options.grouping == .none ? nil : options.grouping.rawValue,
                                     groupsItemsIntoCollections: options.collectionGroupingOverride)
    }

    private func key(_ scope: Scope) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(scope))?.base64EncodedString()
    }
}

private let groupingCatchAllLabels: Set = ["Other", "Unknown", "Unrated"]

struct LibraryTitleGroup<Entry>: Identifiable {
    let id: String
    let title: String
    let items: [Entry]

    static func sections(for items: [Entry], grouping: LibraryBrowsingPreferences.Grouping,
                         title: (Entry) -> MediaItem) -> [Self] {
        switch grouping {
        case .none:
            return []
        case .genres:
            return namedSections(items, key: "genre", fallback: ("Other", String(localized: "Other"))) {
                title($0).genres ?? []
            }
        case .studio:
            return namedSections(items, key: "studio", fallback: ("Unknown", String(localized: "Unknown"))) {
                title($0).studios?.map(\.name) ?? []
            }
        case .decade:
            let groups = Dictionary(grouping: items) { title($0).productionYear.map { $0 / 10 * 10 } }
            return groups.keys.sorted { ($0 ?? Int.min) > ($1 ?? Int.min) }.map { decade in
                let id = "decade." + (decade.map(String.init) ?? "unknown")
                let title = decade.map { "\($0)s" } ?? String(localized: "Unknown")
                return Self(id: id, title: title, items: groups[decade, default: []])
            }
        case .parentalRating:
            let groups = Dictionary(grouping: items) { item in
                let rating = title(item).officialRating?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return rating.isEmpty ? "Unrated" : rating
            }
            let order = groups.keys.map(ParentalRatingOrder.init).sorted()
            return order.map { rating in
                let title = rating.label == "Unrated" ? String(localized: "Unrated") : rating.label
                return Self(id: "rating." + rating.label, title: title, items: groups[rating.label, default: []])
            }
        }
    }

    private static func namedSections(_ items: [Entry], key: String, fallback: (label: String, title: String),
                                      names: (Entry) -> [String]) -> [Self] {
        var groups: [String: [Entry]] = [:]
        for item in items {
            let labels = names(item)
            if labels.isEmpty {
                groups[fallback.label, default: []].append(item)
            } else {
                for label in Set(labels) where !label.isEmpty {
                    groups[label, default: []].append(item)
                }
            }
        }
        return groups.keys.sorted { lhs, rhs in
            let lhsCatchAll = groupingCatchAllLabels.contains(lhs)
            let rhsCatchAll = groupingCatchAllLabels.contains(rhs)
            if lhsCatchAll != rhsCatchAll { return !lhsCatchAll }
            return lhs.utf16.lexicographicallyPrecedes(rhs.utf16)
        }.map { label in
            Self(id: "\(key).\(label)", title: label == fallback.label ? fallback.title : label, items: groups[label, default: []])
        }
    }
}

extension LibraryTitleGroup where Entry == MediaItem {
    static func sections(for items: [MediaItem], grouping: LibraryBrowsingPreferences.Grouping) -> [Self] {
        sections(for: items, grouping: grouping, title: { $0 })
    }
}

private struct ParentalRatingOrder: Comparable {
    let label: String
    let sortsLast: Bool
    let severity: Int

    init(label: String) {
        self.label = label
        sortsLast = groupingCatchAllLabels.contains(label)
        let unrated = ["UNRATED", "NOT RATED", "NR", "UR", "UNKNOWN", "OTHER"].contains(label.uppercased())
        severity = ParentalRatingSeverity.rankedValue(for: label) ?? (unrated ? 999 : 500)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.sortsLast != rhs.sortsLast { return !lhs.sortsLast }
        if lhs.severity != rhs.severity { return lhs.severity < rhs.severity }
        return lhs.label.utf16.lexicographicallyPrecedes(rhs.label.utf16)
    }
}
