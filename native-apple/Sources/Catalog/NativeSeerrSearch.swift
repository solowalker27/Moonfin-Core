import Foundation

enum NativeSeerrSearch {
    struct Query: Equatable {
        let term: String
        let context: MoonbaseFeatureContext

        init?(term: String, context: MoonbaseFeatureContext?, status: SeerrAccountStatus?, allowsRequests: Bool,
              scopedToLibrary: Bool) {
            let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard allowsRequests, !scopedToLibrary, Self.supports(term), let context, !context.session.token.isEmpty,
                  status?.enabled == true, status?.authenticated == true else { return nil }
            self.term = term
            self.context = context
        }

        static func supports(_ term: String) -> Bool {
            CatalogSearchTerm(term)?.isTitleSearch == true
        }

        var client: SeerrClient {
            SeerrClient(server: MediaServer(session: context.session), companion: context.companion)
        }
    }

    static func prefersRequests(from origin: SeerrAccountScope?, for query: Query?, hasResults: Bool) -> Bool {
        guard hasResults, let origin, let query else { return false }
        return origin == SeerrAccountScope(session: query.context.session, companion: query.context.companion)
    }

    static func titles(_ items: [SeerrTitle], excluding existing: Set<String> = []) -> [SeerrTitle] {
        var seen = existing
        return items.filter {
            $0.kind != nil && $0.tmdbID > 0 && $0.mediaInfo?.status != 6 && seen.insert($0.id).inserted
        }
    }
}
