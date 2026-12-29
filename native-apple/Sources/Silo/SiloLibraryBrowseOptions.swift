import Foundation

struct SiloLibraryBrowseOptions: Equatable, Sendable {
    static let availableSorts: [LibrarySort] = [.title, .newest, .released, .rating]

    let sort: LibrarySort
    private let playedStatus: LibraryBrowseFilters.PlayedStatus
    private let favoritesOnly: Bool
    private let facetSelection: SiloLibraryFacetSelection

    init(sort: LibrarySort = .title, filters: LibraryBrowseFilters = .init(), facetSelection: SiloLibraryFacetSelection = .init()) {
        self.sort = Self.availableSorts.contains(sort) ? sort : .title
        playedStatus = filters.playedStatus
        favoritesOnly = filters.favoritesOnly
        self.facetSelection = facetSelection
    }

    var catalogSort: String {
        switch sort {
        case .title, .lastPlayed, .lastPlayedDescending, .runtime, .runtimeDescending,
             .criticRating, .criticRatingDescending, .random, .playCount, .playCountDescending,
             .dateEpisodeAdded, .dateEpisodeAddedDescending: "title"
        case .newest: "-added_at"
        case .released: "-release_date"
        case .rating: "-rating_tmdb"
        }
    }

    private struct Rule: Encodable {
        enum Value: Encodable {
            case flag(Bool)
            case text(String)

            func encode(to encoder: Encoder) throws {
                var container = encoder.singleValueContainer()
                switch self {
                case .flag(let value): try container.encode(value)
                case .text(let value): try container.encode(value)
                }
            }
        }

        let field: String
        let op = "is"
        let value: Value
    }

    private struct RuleGroup: Encodable {
        let match = "any"
        let rules: [Rule]
    }

    private struct LetterRequest: Encodable {
        let libraryID: String
        let type: String
        let order = "asc"
        let groups: [RuleGroup]?

        enum CodingKeys: String, CodingKey {
            case libraryID = "library_id"
            case type, order, groups
        }
    }

    private var groups: [RuleGroup] {
        let playedRule: Rule? = switch playedStatus {
        case .all: nil
        case .played: Rule(field: "watched", value: .flag(true))
        case .unplayed: Rule(field: "watched", value: .flag(false))
        case .inProgress: Rule(field: "in_progress", value: .flag(true))
        }
        var groups = [facetGroup(.genres), facetGroup(.contentRatings)].compactMap { $0 }
        if let playedRule { groups.append(RuleGroup(rules: [playedRule])) }
        if favoritesOnly { groups.append(RuleGroup(rules: [Rule(field: "favorited", value: .flag(true))])) }
        groups += [facetGroup(.audioLanguages), facetGroup(.subtitleLanguages)].compactMap { $0 }
        return groups
    }

    private func facetGroup(_ facet: SiloLibraryFacet) -> RuleGroup? {
        let values = facetSelection[facet].sorted()
        guard !values.isEmpty else { return nil }
        return RuleGroup(rules: values.map { Rule(field: facet.ruleField, value: .text($0)) })
    }

    func catalogGroups() throws -> String? {
        let groups = self.groups
        guard !groups.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(groups), as: UTF8.self)
    }

    func letterIndexBody(libraryID: String, type: String) throws -> Data {
        let groups = self.groups
        let request = LetterRequest(libraryID: libraryID, type: type, groups: groups.isEmpty ? nil : groups)
        return try JSONEncoder().encode(request)
    }
}
