import Foundation

enum LibraryVideoQuality: String, CaseIterable, Codable, Comparable, Sendable {
    case sd, hd, uhd, threeD

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .sd: "SD"
        case .hd: "HD"
        case .uhd: "4K"
        case .threeD: "3D"
        }
    }

    static func supports(scope: GenreScope?, collectionType: String?) -> Bool {
        if let scope, [GenreScope.albums, .songs, .books].contains(scope) { return false }
        let nonVideo = ["music", "books", "audiobooks", "playlists", "photos"]
        return !nonVideo.contains(collectionType?.lowercased() ?? "")
    }

    static func available(for kinds: [ServerKind]) -> [Self] {
        guard !kinds.isEmpty else { return [] }
        return allCases.filter { quality in
            switch quality {
            case .sd, .hd: true
            case .uhd: !kinds.contains(.emby)
            case .threeD: kinds.allSatisfy(\.supportsExtraVideoLibraryFilters)
            }
        }
    }

    static func query(for kind: ServerKind, selection: Set<Self>) -> [URLQueryItem] {
        let enabled = selection.intersection(available(for: [kind]))
        let includesSD = enabled.contains(.sd)
        let includesHD = enabled.contains(.hd)
        let isHD = includesHD == includesSD ? nil : includesHD
        if kind == .plex {
            if enabled.contains(.uhd) { return [URLQueryItem(name: "resolution", value: "4k")] }
            guard let isHD else { return [] }
            return [URLQueryItem(name: "resolution", value: isHD ? "720,1080,4k" : "sd,480,576")]
        }
        var query: [URLQueryItem] = []
        if let isHD {
            query.append(URLQueryItem(name: kind == .emby ? "IsHD" : "IsHd", value: String(isHD)))
        }
        if enabled.contains(.uhd) { query.append(URLQueryItem(name: "Is4K", value: "true")) }
        if enabled.contains(.threeD) { query.append(URLQueryItem(name: "Is3D", value: "true")) }
        return query
    }
}
