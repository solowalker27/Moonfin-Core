import Foundation

struct SiloLibraryBrowseOptions: Equatable, Sendable {
    let sort: LibrarySort
    private let playedStatus: LibraryBrowseFilters.PlayedStatus
    private let favoritesOnly: Bool

    init(sort: LibrarySort = .title, filters: LibraryBrowseFilters = .init()) {
        self.sort = sort
        playedStatus = filters.playedStatus
        favoritesOnly = filters.favoritesOnly
    }

    var catalogSort: String {
        switch sort {
        case .title: "title"
        case .newest: "-added_at"
        case .released: "-release_date"
        case .rating: "-rating_tmdb"
        }
    }

    private struct Rule: Encodable {
        let field: String
        let op = "is"
        let value: Bool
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
        case .played: Rule(field: "watched", value: true)
        case .unplayed: Rule(field: "watched", value: false)
        case .inProgress: Rule(field: "in_progress", value: true)
        }
        var rules: [Rule] = []
        if let playedRule { rules.append(playedRule) }
        if favoritesOnly { rules.append(Rule(field: "favorited", value: true)) }
        return rules.map { RuleGroup(rules: [$0]) }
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
