import Foundation
import Observation

struct SeerrBrowseOptions: Hashable, Sendable {
    enum Sort: String, CaseIterable, Identifiable, Sendable {
        case popularity, rating, releaseDate, title, revenue
        var id: Self { self }

        var name: String {
            switch self {
            case .popularity: "Popularity"
            case .rating: "Rating"
            case .releaseDate: "Release Date"
            case .title: "Title"
            case .revenue: "Revenue"
            }
        }

        var defaultsToAscending: Bool { self == .title }

        func field(for kind: SeerrKind) -> String {
            switch self {
            case .popularity: "popularity"
            case .rating: "vote_average"
            case .releaseDate: kind == .tv ? "first_air_date" : "primary_release_date"
            case .title: kind == .tv ? "name" : "original_title"
            case .revenue: kind == .tv ? "popularity" : "revenue"
            }
        }
    }

    enum ReleaseWindow: String, CaseIterable, Identifiable, Sendable {
        case any, twenties, tens, aughts, nineties, eighties, older
        var id: Self { self }

        var title: String {
            switch self {
            case .any: "Any Date"
            case .twenties: "2020 and Later"
            case .tens: "2010s"
            case .aughts: "2000s"
            case .nineties: "1990s"
            case .eighties: "1980s"
            case .older: "Before 1980"
            }
        }

        var years: (from: Int?, through: Int?) {
            switch self {
            case .any: (nil, nil)
            case .twenties: (2020, nil)
            case .tens: (2010, 2019)
            case .aughts: (2000, 2009)
            case .nineties: (1990, 1999)
            case .eighties: (1980, 1989)
            case .older: (nil, 1979)
            }
        }
    }

    enum Runtime: String, CaseIterable, Identifiable, Sendable {
        case any, underHalfHour, halfToFullHour, oneToTwoHours, overTwoHours
        var id: Self { self }

        var title: String {
            switch self {
            case .any: "Any Runtime"
            case .underHalfHour: "Under 30 min"
            case .halfToFullHour: "30–60 min"
            case .oneToTwoHours: "1–2 hr"
            case .overTwoHours: "Over 2 hr"
            }
        }

        var minutes: (from: Int?, through: Int?) {
            switch self {
            case .any: (nil, nil)
            case .underHalfHour: (nil, 30)
            case .halfToFullHour: (30, 60)
            case .oneToTwoHours: (60, 120)
            case .overTwoHours: (120, nil)
            }
        }
    }

    enum TVStatus: Int, CaseIterable, Identifiable, Sendable {
        case returning, planned, inProduction, ended, canceled, pilot
        var id: Self { self }

        var title: String {
            switch self {
            case .returning: "Returning"
            case .planned: "Planned"
            case .inProduction: "In Production"
            case .ended: "Ended"
            case .canceled: "Canceled"
            case .pilot: "Pilot"
            }
        }
    }

    var sort: Sort = .popularity
    var ascending: Bool?
    var genreIDs: Set<Int> = []
    var releaseWindow: ReleaseWindow = .any
    var runtime: Runtime = .any
    var minimumRating: Int?
    var minimumVotes: Int?
    var tvStatuses: Set<TVStatus> = []
    var language = ""

    func clearingFilters() -> Self {
        var cleared = Self()
        cleared.sort = sort
        cleared.ascending = ascending
        return cleared
    }

    func changingMediaKind(to kind: SeerrKind) -> Self {
        var updated = self
        updated.genreIDs = []
        updated.tvStatuses = []
        if kind == .tv, sort == .revenue {
            updated.sort = .popularity
            updated.ascending = nil
        }
        return updated
    }

    func query(kind: SeerrKind, page: Int) -> [URLQueryItem] {
        let field = sort.field(for: kind)
        let direction = (ascending ?? sort.defaultsToAscending) ? "asc" : "desc"
        var list = [
            URLQueryItem(name: "page", value: String(max(1, page))),
            URLQueryItem(name: "sortBy", value: "\(field).\(direction)")
        ]
        if !genreIDs.isEmpty {
            list.append(URLQueryItem(name: "genre", value: genreIDs.sorted().map(String.init).joined(separator: ",")))
        }
        if kind == .tv, !tvStatuses.isEmpty {
            let statuses = tvStatuses.map(\.rawValue).sorted().map(String.init).joined(separator: "|")
            list.append(URLQueryItem(name: "status", value: statuses))
        }
        if !language.isEmpty { list.append(URLQueryItem(name: "language", value: language)) }
        let numbers: [(String, Int?)] = [
            ("voteAverageGte", minimumRating), ("voteCountGte", minimumVotes),
            ("withRuntimeGte", runtime.minutes.from), ("withRuntimeLte", runtime.minutes.through)
        ]
        list += numbers.compactMap { name, value in value.map { URLQueryItem(name: name, value: String($0)) } }
        let dateField = kind == .tv ? "firstAirDate" : "primaryReleaseDate"
        if let from = releaseWindow.years.from {
            list.append(URLQueryItem(name: dateField + "Gte", value: "\(from)-01-01"))
        }
        if let through = releaseWindow.years.through {
            list.append(URLQueryItem(name: dateField + "Lte", value: "\(through)-12-31"))
        }
        return list
    }
}

struct SeerrGenreBrowseAnchor: Hashable, Sendable {
    let kind: SeerrKind
    let id: Int

    init?(kind: SeerrKind, id: Int) {
        guard id > 0 else { return nil }
        self.kind = kind
        self.id = id
    }

    func supports(_ kind: SeerrKind, genres: [SeerrDiscoveryGenre]) -> Bool {
        kind == self.kind || genres.contains {
            $0.id == id && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func applying(to options: SeerrBrowseOptions) -> SeerrBrowseOptions {
        var scoped = options
        scoped.genreIDs = Set(options.genreIDs.filter { $0 > 0 })
        scoped.genreIDs.insert(id)
        return scoped
    }
}

struct SeerrBrowseResultFilter: Hashable {
    enum Availability: CaseIterable, Hashable {
        case all, available, requested

        var title: LocalizedStringResource {
            switch self {
            case .all: LocalizedStringResource("All")
            case .available: LocalizedStringResource("Available")
            case .requested: LocalizedStringResource("Requested")
            }
        }

        func permits(status: Int?) -> Bool {
            switch self {
            case .all: true
            case .available: status == 4 || status == 5
            case .requested: status == 2 || status == 3
            }
        }
    }

    var availability = Availability.all
    var initial = ""

    var isActive: Bool { availability != .all || !initial.isEmpty }

    func permits(_ item: SeerrTitle) -> Bool {
        guard availability.permits(status: item.mediaInfo?.status) else { return false }
        guard !initial.isEmpty else { return true }
        let title = (item.title ?? item.seriesName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = title.utf16.first else { return false }
        // Match the reference's first code unit and ASCII buckets, including # for non-ASCII initials.
        let upper = UnicodeScalar(first).map { String($0).uppercased() } ?? ""
        if initial == "#" { return !upper.utf16.contains { (65...90).contains($0) } }
        return upper == initial
    }
}

struct SeerrDiscoveryGenre: Decodable, Identifiable, Sendable {
    let id: Int
    let name: String
    let backdrops: [String]?
}

struct SeerrDiscoveryLanguage: Decodable, Identifiable, Sendable {
    let isoCode: String
    let name: String
    let englishName: String?

    enum CodingKeys: String, CodingKey {
        case isoCode = "iso_639_1", name, englishName = "english_name"
    }

    var id: String { isoCode }
    var label: String {
        if let englishName, !englishName.isEmpty { return englishName }
        return name.isEmpty ? isoCode : name
    }
}

struct SeerrWatchlistPage: Decodable {
    let totalPages: Int?
    let items: [SeerrTitle]

    private enum CodingKeys: String, CodingKey { case totalPages, results }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        totalPages = try values.decodeIfPresent(Int.self, forKey: .totalPages)
        items = try values.decodeIfPresent([Record].self, forKey: .results)?.compactMap(\.title) ?? []
    }

    private struct Record: Decodable {
        let title: SeerrTitle?

        init(from decoder: Decoder) {
            if let value = try? SeerrTitle(from: decoder, watchlistRecord: true), value.kind != nil {
                title = value
            } else {
                title = nil
            }
        }
    }
}

@MainActor
@Observable
final class SeerrWatchlistState {
    private var decisions: [String: Bool] = [:]
    private var changing: Set<String> = []
    private(set) var revision = 0

    func contains(_ title: SeerrTitle, fallback: Bool) -> Bool {
        decisions[title.id] ?? fallback
    }

    func isChanging(_ title: SeerrTitle) -> Bool { changing.contains(title.id) }

    func set(_ membership: Bool, for title: SeerrTitle,
             send: (SeerrClient.Endpoint) async throws -> Void) async throws {
        guard let kind = title.kind, title.tmdbID > 0 else { return }
        guard changing.insert(title.id).inserted else { return }
        defer { changing.remove(title.id) }
        let previous = decisions.updateValue(membership, forKey: title.id)

        do {
            if membership {
                try await send(.addWatchlist(kind: kind, id: title.tmdbID, title: title.name))
            } else {
                try await send(.removeWatchlist(kind: kind, id: title.tmdbID))
            }
            revision += 1
        } catch {
            decisions[title.id] = previous
            throw error
        }
    }
}
