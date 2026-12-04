import Foundation

enum LibraryVideoSource: String, CaseIterable, Codable, Comparable, Sendable {
    case dvd = "Dvd"
    case bluRay = "BluRay"
    case iso = "Iso"

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .dvd: "DVD"
        case .bluRay: "Blu-ray"
        case .iso: "ISO"
        }
    }

    static func available(for kinds: [ServerKind]) -> [Self] {
        !kinds.isEmpty && kinds.allSatisfy(\.supportsExtraVideoLibraryFilters) ? allCases : []
    }

    static func query(for kind: ServerKind, selection: Set<Self>) -> [URLQueryItem] {
        let sources = available(for: [kind]).filter(selection.contains).map(\.rawValue)
        guard !sources.isEmpty else { return [] }
        return [URLQueryItem(name: "VideoTypes", value: sources.joined(separator: ","))]
    }
}
