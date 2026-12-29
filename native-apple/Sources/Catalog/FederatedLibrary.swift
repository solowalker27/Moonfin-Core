import Foundation

struct FederatedLibrary: Sendable {
    enum Kind: String, CaseIterable, Identifiable, Sendable {
        case movies, shows = "tvshows"

        var id: Self { self }
        var title: String { self == .movies ? "Movies" : "TV Shows" }
        var icon: String { self == .movies ? "film" : "tv" }
        var itemType: String { self == .movies ? "Movie" : "Series" }
    }

    struct Member: Equatable, Sendable {
        let session: ServerSession
        let libraryID: String
    }

    struct Group: Identifiable, Equatable, Sendable {
        let kind: Kind
        let members: [Member]
        var id: Kind { kind }
        var isJellyfinGroup: Bool { !members.isEmpty && members.allSatisfy { $0.session.kind == .jellyfin } }
        var videoQualityOptions: [LibraryVideoQuality] {
            LibraryVideoQuality.available(for: members.map(\.session.kind))
        }

        var videoFeatureOptions: [LibraryVideoFeature] {
            LibraryVideoFeature.available(for: members.map(\.session.kind))
        }

        var videoSourceOptions: [LibraryVideoSource] {
            LibraryVideoSource.available(for: members.map(\.session.kind))
        }

        var seriesStatusOptions: [LibrarySeriesStatus] {
            LibrarySeriesStatus.available(for: members.map(\.session.kind), isSeries: kind == .shows)
        }

        var myRatingOptions: [LibraryMyRating] {
            LibraryMyRating.available(for: members.map(\.session.kind))
        }

        var supportsCriticRating: Bool {
            LibrarySort.supportsCriticRating(for: members.map(\.session.kind))
        }

        func supportedBrowseFilters(_ filters: LibraryBrowseFilters) -> LibraryBrowseFilters {
            filters.restrictingVideoQuality(to: videoQualityOptions)
                .restrictingVideoFeatures(to: videoFeatureOptions)
                .restrictingVideoSources(to: videoSourceOptions)
                .restrictingSeriesStatus(to: seriesStatusOptions)
                .restrictingMyRating(to: myRatingOptions)
        }
    }

    struct Discovery: Sendable {
        let groups: [Group]
        let failedServerCount: Int
    }

    typealias LibraryLoader = @Sendable (ServerSession) async throws -> [MediaItem]
    var loadLibraries: LibraryLoader = { try await MediaServer(session: $0).navigationLibraries() }

    func discover(_ sessions: [ServerSession]) async throws -> Discovery {
        let libraries = await withTaskGroup(of: (Int, [MediaItem]?).self) { group in
            for (index, session) in sessions.enumerated() {
                group.addTask { (index, try? await loadLibraries(session)) }
            }
            var indexed = Array<[MediaItem]?>(repeating: nil, count: sessions.count)
            for await (index, titles) in group { indexed[index] = titles }
            return indexed
        }
        try Task.checkCancellation()
        let groups = Kind.allCases.compactMap { kind -> Group? in
            let members = zip(sessions, libraries).flatMap { session, items in
                (items ?? []).filter { $0.collectionType == kind.rawValue }.map { Member(session: session, libraryID: $0.id) }
            }
            guard Set(members.map(\.session.accountID)).count > 1 else { return nil }
            return Group(kind: kind, members: members)
        }
        return Discovery(groups: groups, failedServerCount: libraries.count(where: { $0 == nil }))
    }

    struct Card: Identifiable, Sendable {
        private(set) var copies: [FederatedSearch.Hit]
        var primary: FederatedSearch.Hit { copies[0] }
        var id: FederatedSearch.Hit.ID { primary.id }

        init(_ hit: FederatedSearch.Hit) { copies = [hit] }

        mutating func add(_ hit: FederatedSearch.Hit) {
            if !copies.contains(where: { $0.id == hit.id }) { copies.append(hit) }
        }

        func matches(_ query: String) -> Bool {
            query.isEmpty || copies.contains {
                $0.item.name.localizedStandardContains(query) || $0.item.originalTitle?.localizedStandardContains(query) == true
            }
        }
    }

    struct CardIndex: Sendable {
        private(set) var cards: [Card] = []
        private var providerIndex: [String: Int] = [:]
        private var seen = Set<FederatedSearch.Hit.ID>()

        mutating func insert(_ hit: FederatedSearch.Hit) {
            guard seen.insert(hit.id).inserted else { return }
            let keys = Self.providerKeys(hit.item)
            if let existing = keys.compactMap({ providerIndex[$0] }).min() {
                cards[existing].add(hit)
                for key in keys where providerIndex[key] == nil { providerIndex[key] = existing }
            } else {
                for key in keys { providerIndex[key] = cards.count }
                cards.append(Card(hit))
            }
        }

        private static func providerKeys(_ item: MediaItem) -> [String] {
            (item.providerIDs ?? [:]).compactMap { key, value in
                let provider = key.lowercased()
                let identifier = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let number: Int? = switch provider {
                case "tmdb", "tvdb": Int(identifier)
                case "imdb" where identifier.hasPrefix("tt"): Int(identifier.dropFirst(2))
                default: nil
                }
                guard let number, number > 0 else { return nil }
                return "\(item.type):\(provider):\(identifier)"
            }
        }
    }

    struct Snapshot: Sendable {
        let cards: [Card]
        let hasMore: Bool
        let failedServerCount: Int
        let allSourcesUnavailable: Bool
    }

    struct Pager: Sendable {
        typealias Loader = @Sendable (Member, Int, LibrarySort, LibraryFilter) async throws -> MediaPage

        private struct Cursor {
            let member: Member
            var buffer: ArraySlice<MediaItem> = []
            var offset = 0
            var exhausted = false
            var failed = false

            var needsPage: Bool { buffer.isEmpty && !exhausted }
        }

        private let sort: LibrarySort
        private let filter: LibraryFilter
        private let pageSize: Int
        private let loadPage: Loader
        private var cursors: [Cursor]
        private var titles = CardIndex()

        init(group: Group, sort: LibrarySort, filter: LibraryFilter, pageSize: Int = MediaServer.pageSize,
             browseFilters: LibraryBrowseFilters? = nil, includesGroupingMetadata: Bool = false,
             loadPage: Loader? = nil) {
            self.sort = sort.limitingCriticRating(to: group.supportsCriticRating).limitingActivity(to: nil)
                .limitingRandom(to: false)
            self.filter = filter
            self.pageSize = pageSize
            let availableFilters = browseFilters.map { group.supportedBrowseFilters($0) }
            self.loadPage = loadPage ?? { member, offset, sort, filter in
                try await MediaServer(session: member.session).federatedLibraryItems(
                    libraryID: member.libraryID, itemType: group.kind.itemType, offset: offset, sort: sort, filter: filter,
                    browseFilters: availableFilters, includesGroupingMetadata: includesGroupingMetadata
                )
            }
            cursors = group.members.map { Cursor(member: $0) }
        }

        mutating func next(limit: Int = MediaServer.pageSize) async throws -> Snapshot {
            let target = titles.cards.count + max(0, limit)
            while titles.cards.count < target {
                try Task.checkCancellation()
                try await refill()
                guard let index = nextCursor() else { break }
                guard let item = cursors[index].buffer.popFirst() else { break }
                titles.insert(FederatedSearch.Hit(session: cursors[index].member.session, item: item))
            }
            let failed = cursors.filter(\.failed).map(\.member.session.accountID)
            return Snapshot(cards: titles.cards, hasMore: cursors.contains { !$0.buffer.isEmpty || $0.needsPage },
                            failedServerCount: Set(failed).count,
                            allSourcesUnavailable: !cursors.isEmpty && cursors.allSatisfy(\.failed))
        }

        private mutating func refill() async throws {
            let pending = cursors.indices.filter { cursors[$0].needsPage }
            guard !pending.isEmpty else { return }
            let cursorList = cursors, load = loadPage, sort = sort, filter = filter
            let pages = await withTaskGroup(of: (Int, MediaPage?).self) { group in
                for index in pending {
                    let cursor = cursorList[index]
                    group.addTask { (index, try? await load(cursor.member, cursor.offset, sort, filter)) }
                }
                var fetched: [(Int, MediaPage?)] = []
                for await answer in group { fetched.append(answer) }
                return fetched
            }
            try Task.checkCancellation()
            for (index, page) in pages {
                guard let page else {
                    cursors[index].failed = true
                    cursors[index].exhausted = true
                    continue
                }
                let newOffset = cursors[index].offset + page.items.count
                cursors[index].buffer = page.items[...]
                cursors[index].offset = newOffset
                cursors[index].exhausted = page.items.isEmpty || (page.total.map { newOffset >= $0 } ?? (page.items.count < pageSize))
            }
        }

        private func nextCursor() -> Int? {
            cursors.indices.filter { !cursors[$0].buffer.isEmpty }.min { lhs, rhs in
                guard let a = cursors[lhs].buffer.first, let b = cursors[rhs].buffer.first else { return lhs < rhs }
                return precedes(a, b, lhs: lhs, rhs: rhs)
            }
        }

        private func precedes(_ a: MediaItem, _ b: MediaItem, lhs: Int, rhs: Int) -> Bool {
            switch sort {
            case .newest:
                if a.dateCreated != b.dateCreated { return (a.dateCreated ?? "") > (b.dateCreated ?? "") }
            case .released:
                if a.premiereDate != b.premiereDate { return (a.premiereDate ?? "") > (b.premiereDate ?? "") }
            case .rating:
                if a.communityRating != b.communityRating { return (a.communityRating ?? 0) > (b.communityRating ?? 0) }
            case .lastPlayed, .lastPlayedDescending, .runtime, .runtimeDescending, .criticRating, .criticRatingDescending:
                let order = LibraryDirectionalSortOrdering.compare(a, b, sort: sort)
                return order == .orderedSame ? lhs < rhs : order == .orderedAscending
            case .title, .random, .playCount, .playCountDescending, .dateEpisodeAdded, .dateEpisodeAddedDescending:
                break
            }
            let names = (a.sortName ?? a.name).localizedStandardCompare(b.sortName ?? b.name)
            return names == .orderedSame ? lhs < rhs : names == .orderedAscending
        }

    }
}
