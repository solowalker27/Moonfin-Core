import Foundation

struct MoonbaseWatchPartySuggestion: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let contentID: String
    let title: String
    let subtitle: String?
    let voteCount: Int
    var votedByMe: Bool
    private let timestamp: String?

    enum CodingKeys: String, CodingKey {
        case id, contentID = "content_id", title, subtitle, voteCount = "vote_count"
        case votedByMe = "voted_by_me", timestamp = "created_at"
    }

    init(from decoder: Decoder) throws {
        let changes = try decoder.container(keyedBy: CodingKeys.self)
        id = try changes.decode(String.self, forKey: .id)
        contentID = try changes.decode(String.self, forKey: .contentID)
        title = try changes.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try changes.decodeIfPresent(String.self, forKey: .subtitle)
        voteCount = max(0, try changes.decodeIfPresent(Int.self, forKey: .voteCount) ?? 0)
        votedByMe = try changes.decodeIfPresent(Bool.self, forKey: .votedByMe) ?? false
        timestamp = try changes.decodeIfPresent(String.self, forKey: .timestamp)
    }

    private var createdAt: Date { MoonbaseWatchPartyCommand.date(timestamp) ?? .distantPast }

    static func ordered(_ values: [Self]) -> [Self] {
        var identifiers = Set<String>()
        return values.filter { !$0.id.isEmpty && !$0.contentID.isEmpty && identifiers.insert($0.id).inserted }
            .sorted { (-$0.voteCount, $0.createdAt, $0.id) < (-$1.voteCount, $1.createdAt, $1.id) }
    }
}

struct MoonbaseWatchPartySuggestionState {
    private(set) var items: [MoonbaseWatchPartySuggestion] = []

    mutating func replaceForViewer(_ response: [MoonbaseWatchPartySuggestion]) {
        items = MoonbaseWatchPartySuggestion.ordered(response)
    }

    mutating func mergeBroadcast(_ response: [MoonbaseWatchPartySuggestion]) {
        let mine = Set(items.filter(\.votedByMe).map(\.id))
        items = MoonbaseWatchPartySuggestion.ordered(response.map { suggestion in
            var publicTally = suggestion
            publicTally.votedByMe = mine.contains(publicTally.id)
            return publicTally
        })
    }

    mutating func mergeViewerVotes(_ response: [MoonbaseWatchPartySuggestion]) {
        let ownVotes = Dictionary(uniqueKeysWithValues: MoonbaseWatchPartySuggestion.ordered(response).map { ($0.id, $0.votedByMe) })
        for index in items.indices {
            if let voted = ownVotes[items[index].id] { items[index].votedByMe = voted }
        }
    }
}
