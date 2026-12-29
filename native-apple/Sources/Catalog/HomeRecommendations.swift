import Foundation

struct HomeRecommendationOptions: Codable, Hashable, Sendable {
    enum Scope: String, CaseIterable, Identifiable, Codable, Sendable {
        case movies, shows, both
        var id: Self { self }
        var title: String {
            switch self {
            case .movies: "Movies"
            case .shows: "TV Shows"
            case .both: "Movies and TV Shows"
            }
        }

        func itemTypes(episodes: Bool = false) -> [String] {
            let television = episodes ? "Episode" : "Series"
            switch self {
            case .movies: return ["Movie"]
            case .shows: return [television]
            case .both: return ["Movie", television]
            }
        }
    }

    enum Seed: String, CaseIterable, Identifiable, Codable, Sendable {
        case recent, favorites, random
        var id: Self { self }
        var title: String {
            switch self {
            case .recent: "Recently Watched"
            case .favorites: "Watched Favorites"
            case .random: "Random Watched Titles"
            }
        }
    }

    enum Provider: String, CaseIterable, Identifiable, Codable, Sendable {
        case local, server
        var id: Self { self }
        var title: String { self == .local ? "Moonfin" : "Media Server" }
    }

    var rows = 0
    var scope: Scope = .movies
    var seed: Seed = .recent
    var provider: Provider = .local
    var includeWatched = false
    var limitRating = false

    nonisolated func rowID(_ index: Int) -> String { "recommendations:\(index + 1)" }
    var rowIDs: [String] { (0..<min(max(rows, 0), 5)).map(rowID) }
}

enum HomeRecommendationScoring {
    static let previewLimit = 15

    static func score(_ candidate: MediaItem, anchoredOn base: MediaItem) -> Double {
        let genre = min(35, 7 * overlap(candidate.genres ?? [], base.genres ?? []))
        let tag = min(20, 4 * overlap(candidate.tags ?? [], base.tags ?? []))
        let studios = diminishing(overlap(candidate.studios?.map(\.name) ?? [], base.studios?.map(\.name) ?? []), [12, 8])
        let actors = peopleScore(candidate, base, role: "Actor", weights: [10, 6, 4])
        let directors = peopleScore(candidate, base, role: "Director", weights: [15, 10, 5])
        let writers = peopleScore(candidate, base, role: "Writer", weights: [15, 10, 5])
        let title = relatedTitles(base.name, candidate.name) ? 25 : 0
        var score = Double(genre + tag + studios + actors + directors + writers + title)
        if let year = candidate.productionYear, let baseYear = base.productionYear {
            let difference = abs(Double(year) - Double(baseYear))
            score += 10 * max(0, 1 - difference / 15)
        }
        if let rating = candidate.communityRating {
            if let baseRating = base.communityRating {
                score += max(0, 10 - abs(rating - baseRating))
            } else {
                score += min(max(rating, 0), 10)
            }
        }
        return score
    }

    static func select(_ items: [MediaItem], anchoredOn base: MediaItem, options: HomeRecommendationOptions,
                       limit: Int = previewLimit) -> [MediaItem] {
        let count = max(0, limit)
        var seen = Set([base.id])
        let types = Set(options.scope.itemTypes())
        let maximum = options.limitRating ? ParentalRatingSeverity.rankedValue(for: base.officialRating) : nil
        let eligible = items.filter { item in
            guard !item.id.isEmpty, types.contains(item.type), options.includeWatched || item.userData?.played != true,
                  item.locationType != "Virtual", item.isVirtualItem != true, item.isMissing != true else { return false }
            if let maximum {
                guard let rating = ParentalRatingSeverity.rankedValue(for: item.officialRating), rating <= maximum else { return false }
            }
            return seen.insert(item.id).inserted
        }
        guard options.provider == .local else { return Array(eligible.prefix(count)) }
        return eligible.map { ($0, score($0, anchoredOn: base)) }.sorted { first, second in
            if first.1 != second.1 { return first.1 > second.1 }
            return (first.0.premiereDate ?? "") > (second.0.premiereDate ?? "")
        }.prefix(count).map(\.0)
    }

    static func relatedTitles(_ lhs: String, _ rhs: String) -> Bool {
        let stop: Set<String> = ["the", "and", "with", "from", "under", "over", "about", "chapter", "part", "movie", "film"]
        func words(_ title: String) -> Set<String> {
            let clean = title.lowercased().replacingOccurrences(of: "[^a-z0-9_]+", with: " ", options: .regularExpression)
            return Set(clean.split(separator: " ").map(String.init).filter { $0.count >= 4 && !stop.contains($0) })
        }
        let left = words(lhs)
        let right = words(rhs)
        guard !left.isEmpty, !right.isEmpty else { return false }
        if left.isSubset(of: right) || right.isSubset(of: left) { return true }
        guard left.count == 1, right.count == 1, let a = left.first, let b = right.first else { return false }
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        return long.hasPrefix(short) && long.count - short.count <= 2
    }

    private static func overlap(_ lhs: [String], _ rhs: [String]) -> Int {
        Set(lhs).intersection(rhs).count
    }

    private static func peopleScore(_ candidate: MediaItem, _ base: MediaItem, role: String, weights: [Int]) -> Int {
        let names = { (item: MediaItem) in (item.people ?? []).filter { $0.type == role }.map(\.name) }
        return diminishing(overlap(names(candidate), names(base)), weights)
    }

    private static func diminishing(_ matches: Int, _ weights: [Int]) -> Int {
        weights.prefix(matches).reduce(0, +)
    }
}

enum ParentalRatingSeverity {
    static func rankedValue(for raw: String?) -> Int? {
        guard let rating = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !rating.isEmpty else { return nil }
        switch rating {
        case "G", "TV-G", "TV-Y", "Y", "E", "EC", "U", "AL", "APPROVED", "PASSED": return 10
        case "PG", "TV-Y7", "TV-Y7-FV", "E10+", "6", "7": return 20
        case "TV-PG", "PG-12", "10", "12", "12A": return 30
        case "PG-13", "TV-14", "T", "13", "14", "14A", "15", "15A", "16": return 40
        case "R", "TV-MA", "M", "MA", "MA15+", "18", "18+", "R18": return 50
        case "NC-17", "R-18", "AO", "X", "XXX": return 60
        default: break
        }
        if rating.contains("Y7") { return 20 }
        if rating.contains("TV-Y") { return 10 }
        if rating.contains("TV-MA") || rating.contains("RESTRICTED") { return 50 }
        guard let digits = rating.range(of: "[0-9]+", options: .regularExpression),
              let age = Int(rating[digits]) else { return nil }
        switch age {
        case ...6: return 15
        case ...10: return 25
        case ...12: return 32
        case ...15: return 42
        case ...17: return 52
        default: return 62
        }
    }
}

struct HomeRecommendationShelf: Sendable {
    let id: String
    let anchor: MediaItem
    let items: [MediaItem]
}

struct HomeRecommendationClient: Sendable {
    let server: MediaServer

    func rows(_ options: HomeRecommendationOptions, extendsRail: Bool) async -> [HomeRecommendationShelf] {
        let limit = extendsRail ? 100 : HomeRecommendationScoring.previewLimit
        let requiresMatchingParentID = extendsRail && options.scope != .movies
        let rowIDs = options.rowIDs
        guard !rowIDs.isEmpty, let watched = try? await server.page(.recommendationSeeds(options)).items else { return [] }
        var anchors: [MediaItem] = []
        var seen = Set<String>()
        for item in watched {
            guard !Task.isCancelled, anchors.count < rowIDs.count else { break }
            let id = item.type == "Episode" ? item.seriesID : item.id
            guard let id, !id.isEmpty, seen.insert(id).inserted else { continue }
            if item.type == "Episode" {
                guard let series = try? await server.item(id), series.type == "Series",
                      !requiresMatchingParentID || series.id == id else { continue }
                anchors.append(series)
            } else if options.scope.itemTypes().contains(item.type) {
                anchors.append(item)
            }
        }
        return await withTaskGroup(of: (Int, HomeRecommendationShelf?).self) { group in
            for (index, anchor) in anchors.enumerated() {
                group.addTask { (index, await shelf(id: rowIDs[index], anchor: anchor, options: options, limit: limit)) }
            }
            var result: [(Int, HomeRecommendationShelf)] = []
            for await (index, shelf) in group {
                if let shelf { result.append((index, shelf)) }
            }
            return result.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private func shelf(id: String, anchor: MediaItem, options: HomeRecommendationOptions,
                       limit: Int) async -> HomeRecommendationShelf? {
        async let similar = items(.similar(anchor.id, limit: 100, bypassPlugin: options.provider == .server))
        async let candidates = options.provider == .local
            ? items(.recommendationCandidates(options.scope, genres: anchor.genres ?? [])) : []
        var pool = await similar + candidates
        var selected = HomeRecommendationScoring.select(pool, anchoredOn: anchor, options: options, limit: limit)
        if options.provider == .local, selected.count < HomeRecommendationScoring.previewLimit, !(anchor.genres ?? []).isEmpty {
            pool += await items(.recommendationCandidates(options.scope, genres: []))
            selected = HomeRecommendationScoring.select(pool, anchoredOn: anchor, options: options, limit: limit)
        }
        guard !selected.isEmpty else { return nil }
        return HomeRecommendationShelf(id: id, anchor: anchor, items: selected)
    }

    private func items(_ endpoint: MediaServer.Endpoint) async -> [MediaItem] {
        (try? await server.page(endpoint).items) ?? []
    }
}
