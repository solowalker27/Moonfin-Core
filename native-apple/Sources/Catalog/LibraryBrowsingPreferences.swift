import Foundation

struct LibraryBrowsingPreferences {
    static let storageKey = "libraryBrowsingPreferences"

    enum Layout: String, CaseIterable, Codable, Identifiable {
        case grid = "Grid"
        case list = "List"
        var id: Self { self }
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
        var groupsByDecade = false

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
                       groupsByDecade: saved?.groupsByDecade ?? false)
    }

    mutating func save(_ options: Options, scope: Scope) {
        guard let name = key(scope) else { return }
        libraryOptions[name] = Saved(sort: options.sort.rawValue, filter: options.filter.rawValue,
                                     layout: options.layout, filters: options.filters,
                                     showsAlphabet: options.showsAlphabet,
                                     siloFacets: options.siloFacets.isEmpty ? nil : options.siloFacets,
                                     folderView: options.folderView, folderOrder: options.folderOrder,
                                     groupsByDecade: options.groupsByDecade ? true : nil)
    }

    private func key(_ scope: Scope) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(scope))?.base64EncodedString()
    }
}
