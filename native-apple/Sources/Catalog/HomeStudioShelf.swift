import Foundation

struct HomeStudioShelf: Sendable {
    enum Sort: String, Codable, CaseIterable, Identifiable, Sendable {
        case name = "SortName"
        case dateAdded = "DateCreated,SortName"
        case dateEpisodeAdded = "DateLastContentAdded,SortName"
        case premiereDate = "PremiereDate,SortName"
        case rating = "OfficialRating,SortName"
        case runtime = "Runtime,SortName"
        case random = "Random"
        case criticRating = "CriticRating,SortName"
        case communityRating = "CommunityRating,SortName"
        case datePlayed = "DatePlayed,SortName"
        case playCount = "PlayCount,SortName"
        case albumArtist = "AlbumArtist,Album,SortName"
        case album = "Album,SortName"
        case artist = "Artist,Album,SortName"
        case number = "IndexNumber,SortName"
        case genre = "Genre,SortName"
        case foldersFirst = "IsFolder,SortName"

        var id: Self { self }

        var title: String {
            switch self {
            case .name: String(localized: "Name")
            case .dateAdded: String(localized: "Date Added")
            case .dateEpisodeAdded: String(localized: "Date Episode Added")
            case .premiereDate: String(localized: "Premiere Date")
            case .rating: String(localized: "Rating")
            case .runtime: String(localized: "Runtime")
            case .random: String(localized: "Random")
            case .criticRating: String(localized: "Critic Rating")
            case .communityRating: String(localized: "Community Rating")
            case .datePlayed: String(localized: "Last Played")
            case .playCount: String(localized: "Play Count")
            case .albumArtist: String(localized: "Album Artist")
            case .album: String(localized: "Album")
            case .artist: String(localized: "Artist")
            case .number: String(localized: "Number")
            case .genre: String(localized: "Genre")
            case .foldersFirst: String(localized: "Folders First")
            }
        }

        func value(_ item: MediaItem) -> Double {
            switch self {
            case .dateAdded: Self.date(item.dateCreated)
            case .premiereDate: Self.date(item.premiereDate)
            case .communityRating: item.communityRating ?? -.infinity
            case .criticRating: item.criticRating ?? -.infinity
            case .runtime: item.runtimeTicks.map(Double.init) ?? -.infinity
            default: -.infinity
            }
        }

        private static func date(_ raw: String?) -> Double {
            guard let raw else { return -.infinity }
            if raw.count == 10 {
                let day = Date.ISO8601FormatStyle().year().month().day().dateSeparator(.dash)
                return (try? day.parse(raw))?.timeIntervalSinceReferenceDate ?? -.infinity
            }
            let style = Date.ISO8601FormatStyle(includingFractionalSeconds: raw.contains("."))
            return (try? style.parse(raw))?.timeIntervalSinceReferenceDate ?? -.infinity
        }
    }

    struct Selection: Codable, Hashable, Sendable {
        let accountID: String
        let studioID: String
    }

    struct SelectionDraft {
        private(set) var selected: Set<String>

        func holdsAll(_ authorizedIDs: Set<String>) -> Bool {
            !authorizedIDs.isEmpty && authorizedIDs.isSubset(of: selected)
        }

        mutating func setSelected(_ isSelected: Bool, studioID: String) {
            if isSelected {
                selected.insert(studioID)
            } else {
                selected.remove(studioID)
            }
        }

        mutating func toggleAll(_ authorizedIDs: Set<String>) {
            if holdsAll(authorizedIDs) {
                selected.subtract(authorizedIDs)
            } else {
                selected.formUnion(authorizedIDs)
            }
        }
    }

    struct Options: Codable, Equatable, Sendable {
        var sort: Sort = .name
        var descending = false
        var selected: Set<Selection> = []

        func sorted<Entry>(_ items: [Entry], key: (Entry) -> MediaItem) -> [Entry] {
            if sort == .random { return items.shuffled() }
            return items.enumerated().sorted { left, right in
                let a = key(left.element), b = key(right.element)
                let av = sort.value(a), bv = sort.value(b)
                if av != bv { return descending ? av > bv : av < bv }
                let an = a.name.lowercased(), bn = b.name.lowercased()
                if an == bn { return left.offset < right.offset }
                return descending ? an > bn : an < bn
            }.map(\.element)
        }
    }

    struct Card: Identifiable, Sendable {
        let session: ServerSession
        let item: MediaItem
        let artwork: URL?

        var id: FederatedSearch.Hit.ID { .init(account: session.accountID, item: item.id) }
    }

    typealias Loader = @Sendable (ServerSession, Options, Int, Int) async throws -> StudioBrowser.Page
    typealias Logos = @Sendable (ServerSession) async -> [String: URL]
    private let list: Loader
    private let logos: Logos

    init() {
        self.init(list: { session, options, offset, limit in
            try await StudioBrowser(server: MediaServer(session: session)).page(options: options, offset: offset, limit: limit)
        }, logos: { session in
            await StudioBrowser(server: MediaServer(session: session)).logos()
        })
    }

    init(list: @escaping Loader, logos: @escaping Logos = { _ in [:] }) {
        self.list = list
        self.logos = logos
    }

    func cards(sources: [ServerSession], options: Options) async throws -> [Card] {
        let result = await withTaskGroup(of: (Int, [Card]).self) { tasks in
            for (index, source) in sources.enumerated() {
                let selected = Set(options.selected.lazy.filter { $0.accountID == source.accountID }.map(\.studioID))
                guard options.selected.isEmpty || !selected.isEmpty else { continue }
                tasks.addTask {
                    let cards = try? await sourceCards(source, options: options, selected: selected,
                                                       unfilteredLimit: sources.count == 1 ? 15 : 45)
                    return (index, cards ?? [])
                }
            }
            var lists = Array(repeating: [Card](), count: sources.count)
            for await (index, cards) in tasks { lists[index] = cards }
            return lists.flatMap { $0 }
        }
        try Task.checkCancellation()
        let shouldSort = sources.count > 1 || (!options.selected.isEmpty && options.sort == .random)
        let ordered = shouldSort ? options.sorted(result, key: \.item) : result
        return options.selected.isEmpty ? Array(ordered.prefix(15)) : ordered
    }

    private func sourceCards(_ source: ServerSession, options: Options, selected: Set<String>,
                             unfilteredLimit: Int) async throws -> [Card] {
        var wanted = selected
        var seen = Set<String>()
        var studios: [MediaItem] = []
        var offset = 0
        var requestOptions = options
        if !selected.isEmpty && options.sort == .random { requestOptions.sort = .name }
        repeat {
            try Task.checkCancellation()
            let page = try await list(source, requestOptions, offset, selected.isEmpty ? unfilteredLimit : 200)
            for item in page.studios where seen.insert(item.id).inserted {
                if selected.isEmpty || wanted.remove(item.id) != nil { studios.append(item) }
            }
            guard !wanted.isEmpty, let next = page.nextOffset, next > offset else { break }
            offset = next
        } while true

        guard !studios.isEmpty else { return [] }
        let artwork = await logos(source)
        let browser = StudioBrowser(server: MediaServer(session: source))
        return studios.map { item in Card(session: source, item: item, artwork: browser.artwork(for: item, logos: artwork)) }
    }
}
