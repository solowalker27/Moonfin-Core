import Foundation

enum LibraryVideoFeature: String, CaseIterable, Codable, Comparable, Sendable {
    case subtitles, trailer, extras, themeSong, themeVideo

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .subtitles: "Subtitles"
        case .trailer: "Trailers"
        case .extras: "Extras"
        case .themeSong: "Theme Songs"
        case .themeVideo: "Theme Videos"
        }
    }

    private var parameter: String {
        switch self {
        case .subtitles: "HasSubtitles"
        case .trailer: "HasTrailer"
        case .extras: "HasSpecialFeature"
        case .themeSong: "HasThemeSong"
        case .themeVideo: "HasThemeVideo"
        }
    }

    static func available(for kinds: [ServerKind]) -> [Self] {
        !kinds.isEmpty && kinds.allSatisfy(\.supportsExtraVideoLibraryFilters) ? allCases : []
    }

    static func query(for kind: ServerKind, selection: Set<Self>) -> [URLQueryItem] {
        available(for: [kind]).filter(selection.contains).map {
            URLQueryItem(name: $0.parameter, value: "true")
        }
    }
}

extension ServerKind {
    var supportsExtraVideoLibraryFilters: Bool { self != .plex }
}
