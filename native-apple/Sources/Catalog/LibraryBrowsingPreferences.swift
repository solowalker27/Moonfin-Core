import Foundation

struct LibraryBrowsingPreferences {
    static let storageKey = "libraryBrowsingPreferences"

    enum Layout: String, CaseIterable, Codable, Identifiable {
        case grid = "Grid"
        case list = "List"
        var id: Self { self }
    }

    struct Scope: Codable, Hashable {
        let accountID: String
        let libraryID: String?
        let genreID: String?
        var restricted = false
    }

    struct Options: Equatable {
        var sort: LibrarySort
        var filter: LibraryFilter
        var layout: Layout
    }

    private struct Saved: Codable {
        let sort: String
        let filter: String
        let layout: Layout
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
        return Options(sort: sort, filter: filter, layout: saved?.layout ?? .grid)
    }

    mutating func save(_ options: Options, scope: Scope) {
        guard let name = key(scope) else { return }
        libraryOptions[name] = Saved(sort: options.sort.rawValue, filter: options.filter.rawValue, layout: options.layout)
    }

    private func key(_ scope: Scope) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(scope))?.base64EncodedString()
    }
}
