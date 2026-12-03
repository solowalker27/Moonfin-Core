import Foundation

struct NativeGameSearch {
    struct Query: Equatable, Sendable {
        let term: String
        let context: MoonbaseFeatureContext

        init?(term: String, context: MoonbaseFeatureContext?, active: ServerSession?,
              scopedToLibrary: Bool, kidsMode: Bool) {
            guard !kidsMode, !scopedToLibrary, let context, context.session == active,
                  !context.session.token.isEmpty, case .title(let text)? = CatalogSearchTerm(term) else { return nil }
            self.term = text
            self.context = context
        }

        var client: MoonbaseGamesClient {
            MoonbaseGamesClient(server: MediaServer(session: context.session), companion: context.companion)
        }
    }

    struct Result: Identifiable, Equatable, Sendable {
        struct ID: Hashable, Sendable {
            let account: String
            let library: String
            let game: String
        }

        let accountID: String
        let library: MoonbaseGameLibrary
        let game: MoonbaseGame

        var id: ID { .init(account: accountID, library: library.id, game: game.id) }

        var title: String {
            let name = game.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, name != game.id { return name }
            let filename = game.fileName.map { ($0 as NSString).deletingPathExtension }
            return filename.flatMap { $0.isEmpty ? nil : $0 } ?? game.id
        }
    }

    static func matches(_ term: String, in inventory: [Result]) -> [Result] {
        guard case .title(let word)? = CatalogSearchTerm(term) else { return [] }
        let folded = fold(word)
        guard !folded.isEmpty else { return [] }
        var seen = Set<Result.ID>()
        var results: [Result] = []
        for result in inventory {
            guard !result.game.id.isEmpty,
                  fold(result.game.title).contains(folded) || fold(result.game.fileName ?? "").contains(folded),
                  seen.insert(result.id).inserted else { continue }
            results.append(result)
            if results.count == 24 { break }
        }
        return results
    }

    static func load(_ client: MoonbaseGamesClient) async throws -> [Result] {
        var known = Set<String>()
        let libraries = try await client.libraries().filter { !$0.id.isEmpty && known.insert($0.id).inserted }
        let account = client.identity.account.accountID
        return try await withThrowingTaskGroup(of: (Int, [Result]).self) { group in
            for (index, library) in libraries.enumerated() {
                group.addTask {
                    let games = try await client.games(in: library.id)
                    return (index, games.map { Result(accountID: account, library: library, game: $0) })
                }
            }
            var results = Array(repeating: [Result](), count: libraries.count)
            for try await (index, entries) in group { results[index] = entries }
            return results.flatMap { $0 }
        }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

actor NativeGameSearchInventory {
    typealias Loader = @Sendable (MoonbaseGamesClient) async throws -> [NativeGameSearch.Result]

    private struct Load {
        let id = UUID()
        let task: Task<[NativeGameSearch.Result], Error>
    }

    private let load: Loader
    private var owner: MoonbaseGamesClient.Identity?
    private var cached: [NativeGameSearch.Result]?
    private var pending: Load?

    init(load: @escaping Loader = { try await NativeGameSearch.load($0) }) {
        self.load = load
    }

    func retain(_ identity: MoonbaseGamesClient.Identity?) {
        guard identity != owner else { return }
        pending?.task.cancel()
        pending = nil
        cached = nil
        owner = identity
    }

    func matches(_ query: NativeGameSearch.Query) async throws -> [NativeGameSearch.Result] {
        try Task.checkCancellation()
        let client = query.client
        let identity = client.identity
        retain(identity)
        if let cached { return NativeGameSearch.matches(query.term, in: cached) }

        let request: Load
        if let pending {
            request = pending
        } else {
            request = Load(task: Task { [load] in try await load(client) })
            pending = request
        }
        do {
            let result = try await request.task.value
            guard owner == identity else { throw CancellationError() }
            if pending?.id == request.id {
                cached = result
                pending = nil
            }
            try Task.checkCancellation()
            return NativeGameSearch.matches(query.term, in: result)
        } catch {
            if pending?.id == request.id { pending = nil }
            throw error
        }
    }
}
