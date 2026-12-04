import Foundation

enum LibrarySeriesStatus: String, CaseIterable, Codable, Identifiable, Sendable {
    case all = "All"
    case continuing = "Continuing"
    case ended = "Ended"
    case unreleased = "Unreleased"

    var id: Self { self }

    static func supports(scope: GenreScope?, collectionType: String?) -> Bool {
        collectionType?.lowercased() == "tvshows" || scope?.itemTypes.split(separator: ",").contains("Series") == true
    }

    static func available(for kinds: [ServerKind], isSeries: Bool) -> [Self] {
        guard isSeries, !kinds.isEmpty, kinds.allSatisfy(\.supportsExtraVideoLibraryFilters) else { return [] }
        return kinds.allSatisfy { $0 == .jellyfin } ? allCases : [.all, .continuing, .ended]
    }

    func limited(to options: [Self]) -> Self {
        options.contains(self) ? self : .all
    }

    func parameter(for kind: ServerKind) -> URLQueryItem? {
        guard self != .all, Self.available(for: [kind], isSeries: true).contains(self) else { return nil }
        return URLQueryItem(name: "SeriesStatus", value: rawValue)
    }
}
