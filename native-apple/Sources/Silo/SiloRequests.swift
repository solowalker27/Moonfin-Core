import Foundation

enum SiloRequestSelection: Hashable, Sendable {
    case movie
    case series(Set<Int>)

    var kind: SiloRequestTitle.Kind {
        switch self {
        case .movie: .movie
        case .series: .series
        }
    }

    var seasonNumbers: Set<Int> {
        switch self {
        case .movie: []
        case .series(let seasons): seasons
        }
    }
}

struct SiloRequestSeason: Decodable, Identifiable, Sendable {
    enum State: Int, Sendable { case requestable, unavailable, requested, partlyOwned, owned }

    let number: Int
    let state: State
    var id: Int { number }

    private enum CodingKeys: String, CodingKey { case number = "season_number", availability, requested }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        number = try fields.decode(Int.self, forKey: .number)
        guard number > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .number, in: fields, debugDescription: "Missing valid Silo season number.")
        }
        let availability = try? fields.decode(String.self, forKey: .availability)
        let requested = try fields.decodeIfPresent(Bool.self, forKey: .requested) ?? false
        switch availability {
        case "available": state = .owned
        case "partial", "partially_available": state = .partlyOwned
        case _ where requested: state = .requested
        case "missing": state = .requestable
        default: state = .unavailable
        }
    }
}

struct SiloRequestTitle: Decodable, Identifiable, Sendable {
    enum Kind: String, Decodable, Sendable { case movie, series }

    struct ID: Decodable, Hashable, Sendable {
        let kind: Kind
        let tmdbID: Int

        var accessibilityKey: String { "\(kind.rawValue).\(tmdbID)" }

        private enum CodingKeys: String, CodingKey { case kind = "media_type", tmdbID = "tmdb_id" }

        init(kind: Kind, tmdbID: Int) {
            self.kind = kind
            self.tmdbID = tmdbID
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            kind = try fields.decode(Kind.self, forKey: .kind)
            let number = try fields.identifier(forKey: .tmdbID)
            guard number.utf8.allSatisfy({ (48...57).contains($0) }), let tmdbID = Int(number), tmdbID > 0 else {
                throw DecodingError.dataCorruptedError(forKey: .tmdbID, in: fields, debugDescription: "Missing valid Silo request title ID.")
            }
            self.tmdbID = tmdbID
        }
    }

    enum Status: String, Decodable, Sendable {
        case pending, approved, processing, available, declined, cancelled, failed
        case partiallyAvailable = "partially_available"
    }

    private struct Request: Decodable {
        let state: Status?
        let requestable: Bool
        let requestedByViewer: Bool
        let requestID: String?
        let seasons: Set<Int>?

        enum CodingKeys: String, CodingKey {
            case state, requestable, requestedByViewer = "requested_by_viewer", requestID = "request_id", seasons
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            state = try? fields.decode(Status.self, forKey: .state)
            requestable = (try? fields.decode(Bool.self, forKey: .requestable)) == true
            requestedByViewer = (try? fields.decode(Bool.self, forKey: .requestedByViewer)) == true
            requestID = (try? fields.identifier(forKey: .requestID)).flatMap(validatedSiloRequestID)
            seasons = (try? fields.decode([Int].self, forKey: .seasons)).flatMap(validatedSeasonNumbers)
        }
    }

    private struct SeasonEntry: Decodable {
        let season: SiloRequestSeason?

        init(from decoder: any Decoder) throws { season = try? SiloRequestSeason(from: decoder) }
    }

    let id: ID
    let title: String
    let overview: String?
    let year: Int?
    let displayYear: Int?
    let contentRating: String?
    let isOnWatchlist: Bool?
    let requestStatus: Status?
    let isInLibrary: Bool
    let libraryContentID: String?
    let seasons: [SiloRequestSeason]
    private let isFullyAvailable: Bool
    private let request: Request?
    private let imdbID: String?
    private let tvdbID: Int?
    private let posterPath: String?
    private let backdropPath: String?

    enum CodingKeys: String, CodingKey {
        case libraryContentID = "library_content_id"
        case title, overview, year, request, availability, seasons
        case releaseDate = "release_date", contentRating = "content_rating", isOnWatchlist = "in_watchlist"
        case imdbID = "imdb_id", tvdbID = "tvdb_id", posterPath = "poster_path", backdropPath = "backdrop_path"
    }

    var canRequestMovie: Bool {
        guard id.kind == .movie, !isInLibrary, request?.requestable == true,
              viewerRequest(matching: .movie) == nil else { return false }
        switch requestStatus {
        case .pending, .approved, .processing, .available, .partiallyAvailable: return false
        case .declined, .cancelled, .failed, nil: return true
        }
    }

    var eligibleSeasonNumbers: Set<Int> {
        Set(seasons.lazy.filter { $0.state == .requestable }.map(\.number))
    }

    var canRequestSeries: Bool {
        id.kind == .series && !isFullyAvailable && request?.requestable == true && !eligibleSeasonNumbers.isEmpty
    }

    func viewerRequest(matching selection: SiloRequestSelection) -> SiloRequestReceipt? {
        guard id.kind == selection.kind, let request, request.requestedByViewer,
              let requestID = request.requestID, let status = request.state else { return nil }
        if case .series(let selected) = selection, request.seasons != selected { return nil }
        return SiloRequestReceipt(titleID: id, requestID: requestID, status: status, seasons: selection.seasonNumbers)
    }

    func requestBody(for selection: SiloRequestSelection) throws -> Data {
        switch selection {
        case .movie:
            guard canRequestMovie else { throw SiloRequestSubmissionError.unavailable(.movie) }
        case .series(let selected):
            guard canRequestSeries, !selected.isEmpty, selected.isSubset(of: eligibleSeasonNumbers) else {
                throw SiloRequestSubmissionError.unavailable(.series)
            }
        }
        struct Payload: Encodable {
            let mediaType: String
            let tmdbID: Int
            let tvdbID: Int?
            let imdbID: String?
            let title: String
            let year: Int?
            let overview: String?
            let posterPath: String?
            let backdropPath: String?
            let seasons: [Int]?

            enum CodingKeys: String, CodingKey {
                case mediaType = "media_type", tmdbID = "tmdb_id", tvdbID = "tvdb_id", imdbID = "imdb_id"
                case title, year, overview, posterPath = "poster_path", backdropPath = "backdrop_path", seasons
            }
        }
        return try JSONEncoder().encode(Payload(mediaType: id.kind.rawValue, tmdbID: id.tmdbID, tvdbID: tvdbID, imdbID: imdbID,
            title: title, year: year.flatMap { $0 > 0 ? $0 : nil }, overview: overview, posterPath: posterPath,
            backdropPath: backdropPath, seasons: id.kind == .series ? selection.seasonNumbers.sorted() : nil))
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try ID(from: decoder)
        let name = try fields.decode(String.self, forKey: .title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .title, in: fields, debugDescription: "Missing Silo request title name.")
        }
        title = name
        overview = try? fields.decode(String.self, forKey: .overview)
        year = try? fields.decode(Int.self, forKey: .year)
        let date = try? fields.decode(String.self, forKey: .releaseDate)
        displayYear = year.flatMap { $0 > 0 ? $0 : nil } ?? date.flatMap { raw in
            guard (try? Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().dateSeparator(.dash).parse(raw)) != nil else {
                return nil
            }
            return Int(raw.prefix(4))
        }
        contentRating = (try? fields.decode(String.self, forKey: .contentRating))?.trimmingCharacters(in: .whitespacesAndNewlines)
        imdbID = (try? fields.decode(String.self, forKey: .imdbID)).flatMap { $0.isEmpty ? nil : $0 }
        tvdbID = (try? fields.identifier(forKey: .tvdbID)).flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
        posterPath = try? fields.decode(String.self, forKey: .posterPath)
        backdropPath = try? fields.decode(String.self, forKey: .backdropPath)
        isOnWatchlist = try? fields.decode(Bool.self, forKey: .isOnWatchlist)
        request = try? fields.decode(Request.self, forKey: .request)
        isInLibrary = fields.contains(.libraryContentID) && (try? fields.decodeNil(forKey: .libraryContentID)) == false
        libraryContentID = (try? fields.decode(String.self, forKey: .libraryContentID)).flatMap(validSiloLibraryContentID)
        isFullyAvailable = (try? fields.decode(Status.self, forKey: .availability)) == .available
        requestStatus = isFullyAvailable ? .available : request?.state
        let reported = (try? fields.decode([SeasonEntry].self, forKey: .seasons)) ?? []
        let indexed = Dictionary(reported.compactMap(\.season).map { ($0.number, $0) }, uniquingKeysWith: {
            $0.state.rawValue >= $1.state.rawValue ? $0 : $1
        })
        seasons = indexed.values.sorted { $0.number < $1.number }
    }
}

struct SiloRequestReceipt: Decodable, Equatable, Sendable {
    let titleID: SiloRequestTitle.ID
    let requestID: String
    let status: SiloRequestTitle.Status
    let seasons: Set<Int>

    private enum CodingKeys: String, CodingKey { case id, state, seasons }

    init(titleID: SiloRequestTitle.ID, requestID: String, status: SiloRequestTitle.Status, seasons: Set<Int>) {
        self.titleID = titleID
        self.requestID = requestID
        self.status = status
        self.seasons = seasons
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        titleID = try SiloRequestTitle.ID(from: decoder)
        guard let requestID = validatedSiloRequestID(try fields.identifier(forKey: .id)) else {
            throw SiloClientError.invalidResponse
        }
        self.requestID = requestID
        status = try fields.decode(SiloRequestTitle.Status.self, forKey: .state)
        if titleID.kind == .series {
            guard let seasons = validatedSeasonNumbers(try fields.decode([Int].self, forKey: .seasons)) else {
                throw SiloClientError.invalidResponse
            }
            self.seasons = seasons
        } else {
            seasons = []
        }
    }
}

enum SiloRequestSubmissionError: LocalizedError {
    case unavailable(SiloRequestTitle.Kind), inProgress, unconfirmed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(.movie): "This movie is unavailable to request through Silo."
        case .unavailable(.series): "The selected seasons are unavailable to request through Silo."
        case .inProgress: "A request for this title is already in progress."
        case .unconfirmed(let reason): "Moonfin couldn’t confirm whether Silo received the request. \(reason)"
        }
    }
}

enum SiloRequestCancellationError: LocalizedError {
    case inProgress, noLongerPending, notOwned, unconfirmed(String)

    var errorDescription: String? {
        switch self {
        case .inProgress: "This request is already being checked."
        case .noLongerPending: "Only pending requests can be canceled."
        case .notOwned: "Only the account that made this request can cancel it."
        case .unconfirmed(let reason): "Moonfin couldn’t confirm whether Silo canceled the request. \(reason)"
        }
    }
}

enum SiloWatchlistChangeError: LocalizedError {
    case unavailable, inProgress, unconfirmed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "Silo didn’t provide this title’s Watchlist status."
        case .inProgress: "A Watchlist change is already in progress."
        case .unconfirmed(let reason): "Moonfin couldn’t confirm the Watchlist change. \(reason)"
        }
    }
}

struct SiloRequestLibraryOpening: Sendable {
    let title: SiloTitle
    let profile: SiloClient.ProfileIdentity

    func matches(_ authorized: SiloTitle, forProfile profile: SiloClient.ProfileIdentity) -> Bool {
        self.profile == profile && title.id == authorized.id && title.kind == authorized.kind
    }
}

enum SiloRequestLibraryError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        "This title is no longer available in the Silo library."
    }
}

private func validSiloLibraryContentID(_ value: String) -> String? {
    let pathDelimiters = CharacterSet(charactersIn: "#%/?\\")
    guard (1...512).contains(value.utf8.count), value != ".", value != "..",
          value.utf8.allSatisfy({ (33...126).contains($0) }),
          value.rangeOfCharacter(from: pathDelimiters) == nil else { return nil }
    return value
}

private func validatedSiloRequestID(_ value: String) -> String? {
    guard value.utf8.allSatisfy({ (48...57).contains($0) }), (UInt64(value) ?? 0) > 0 else { return nil }
    return value
}

private func validatedSeasonNumbers(_ values: [Int]) -> Set<Int>? {
    guard !values.isEmpty, values.allSatisfy({ $0 > 0 }) else { return nil }
    return Set(values)
}

enum SiloRequestDiscoverFeed: String, Identifiable, Sendable {
    case trendingMovies = "trending_movies"
    case trendingSeries = "trending_series"
    case popularMovies = "popular_movies"
    case popularSeries = "popular_series"

    var id: Self { self }

    var kind: SiloRequestTitle.Kind {
        switch self {
        case .trendingMovies, .popularMovies: .movie
        case .trendingSeries, .popularSeries: .series
        }
    }
}

private struct SiloRequestTitleEntry: Decodable {
    let title: SiloRequestTitle?

    init(from decoder: any Decoder) throws { title = try? SiloRequestTitle(from: decoder) }
}

struct SiloRequestsPage: Decodable, Sendable {
    private let results: [SiloRequestTitleEntry]
    fileprivate let page: Int
    private let totalPages: Int
    private let includesNextPage: Bool
    private let advertisedNextPage: Int?

    private enum CodingKeys: String, CodingKey {
        case results, page
        case totalPages = "total_pages"
        case advertisedNextPage = "next_page"
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        results = try fields.decode([SiloRequestTitleEntry].self, forKey: .results)
        page = try fields.decode(Int.self, forKey: .page)
        totalPages = try fields.decode(Int.self, forKey: .totalPages)
        includesNextPage = fields.contains(.advertisedNextPage)
        advertisedNextPage = try? fields.decode(Int.self, forKey: .advertisedNextPage)
    }

    var items: [SiloRequestTitle] {
        var seen = Set<SiloRequestTitle.ID>()
        return allTitles.filter { !$0.isInLibrary && seen.insert($0.id).inserted }
    }

    var nextPage: Int? { page < totalPages ? page + 1 : nil }

    fileprivate var allTitles: [SiloRequestTitle] { results.compactMap(\.title) }

    fileprivate var nextDiscoverPage: Int? {
        guard includesNextPage else { return nextPage }
        guard let advertisedNextPage, advertisedNextPage > page, advertisedNextPage <= totalPages else { return nil }
        return advertisedNextPage
    }
}

struct SiloRequestDiscoverWindow {
    let feed: SiloRequestDiscoverFeed
    private(set) var items: [SiloRequestTitle] = []
    private(set) var nextPage: Int? = 1

    init(feed: SiloRequestDiscoverFeed) {
        self.feed = feed
    }

    mutating func apply(_ page: SiloRequestsPage) {
        guard page.page == nextPage else { return }
        var seen = Set(items.map(\.id))
        items += page.allTitles.filter { $0.id.kind == feed.kind && seen.insert($0.id).inserted }
        nextPage = page.nextDiscoverPage
    }
}

struct SiloRequestWatchlist: Decodable, Sendable {
    private let entries: [SiloRequestTitleEntry]

    private enum CodingKeys: String, CodingKey { case entries = "items" }

    var items: [SiloRequestTitle] {
        var seen = Set<SiloRequestTitle.ID>()
        return entries.compactMap(\.title).filter { seen.insert($0.id).inserted }
    }
}

struct SiloRequestHistoryEntry: Decodable, Identifiable, Sendable {
    let id: String
    let titleID: SiloRequestTitle.ID
    let title: String
    let status: SiloRequestTitle.Status?
    let seasons: [Int]
    let updatedAt: Date?
    let requesterID: String?

    var canCancel: Bool { status == .pending && validatedSiloRequestID(id) != nil }

    private enum CodingKeys: String, CodingKey {
        case id, title, state, seasons
        case updatedAt = "updated_at"
        case requesterID = "requested_by_user_id"
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.identifier(forKey: .id)
        titleID = try SiloRequestTitle.ID(from: decoder)
        title = try fields.decode(String.self, forKey: .title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.utf8.allSatisfy({ (33...126).contains($0) }), !title.isEmpty else {
            throw SiloClientError.invalidResponse
        }
        status = try? fields.decode(SiloRequestTitle.Status.self, forKey: .state)
        requesterID = (try? fields.identifier(forKey: .requesterID)).flatMap(validatedSiloRequestID)
        let numbers = (try? fields.decode([Int].self, forKey: .seasons)) ?? []
        seasons = titleID.kind == .series ? Set(numbers.filter { $0 >= 0 }).sorted() : []
        updatedAt = (try? fields.decode(String.self, forKey: .updatedAt)).flatMap { raw in
            try? Date.ISO8601FormatStyle(includingFractionalSeconds: raw.contains(".")).parse(raw)
        }
    }
}

struct SiloRequestHistoryPage: Decodable, Sendable {
    private struct Entry: Decodable {
        let request: SiloRequestHistoryEntry?

        init(from decoder: any Decoder) throws { request = try? SiloRequestHistoryEntry(from: decoder) }
    }

    private struct Page: Decodable {
        let nextCursor: String?
        enum CodingKeys: String, CodingKey { case nextCursor = "next_cursor" }
    }

    private let items: [Entry]
    private let page: Page?

    var entries: [SiloRequestHistoryEntry] { items.compactMap(\.request) }

    var nextCursor: String? {
        guard !items.isEmpty, let cursor = page?.nextCursor, !cursor.isEmpty else { return nil }
        return cursor
    }
}

struct SiloRequestHistory {
    private(set) var entries: [SiloRequestHistoryEntry] = []
    private(set) var nextCursor: String?
    private var consumedCursors = Set<String>()

    mutating func update(_ entry: SiloRequestHistoryEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id && $0.titleID == entry.titleID }) else { return }
        entries[index] = entry
    }

    mutating func apply(_ page: SiloRequestHistoryPage, requestedCursor: String?) {
        if let requestedCursor {
            consumedCursors.insert(requestedCursor)
        } else {
            self = SiloRequestHistory()
        }
        var indices = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($0.element.id, $0.offset) })
        for entry in page.entries {
            if let index = indices[entry.id] {
                let previous = entries[index]
                guard previous.titleID == entry.titleID,
                      (entry.updatedAt ?? .distantPast) >= (previous.updatedAt ?? .distantPast) else { continue }
                entries[index] = entry
            } else {
                indices[entry.id] = entries.count
                entries.append(entry)
            }
        }
        nextCursor = page.nextCursor.flatMap { consumedCursors.contains($0) ? nil : $0 }
    }
}

extension SiloClient {
    func requestsAvailable(forProfile profile: ProfileIdentity) async throws -> Bool {
        struct Access: Decodable {
            let enabled: Bool
            let allowed: Bool?

            enum CodingKeys: String, CodingKey { case enabled = "requests_enabled", allowed }
        }

        do {
            let access: Access = try await decoded(["requests", "status"], fresh: true, forProfile: profile)
            return access.enabled && access.allowed != false
        } catch SiloClientError.http(403), SiloClientError.http(404) {
            return false
        }
    }

    func myRequests(cursor: String?, forProfile profile: ProfileIdentity) async throws -> SiloRequestHistoryPage {
        try await requireRequests(forProfile: profile)
        var query = [URLQueryItem(name: "limit", value: "50")]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await decoded(["requests", "mine"], query: query, fresh: true, forProfile: profile)
    }

    func searchRequests(_ text: String, page: Int, forProfile profile: ProfileIdentity) async throws -> SiloRequestsPage {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, page > 0 else { throw SiloClientError.invalidItem }
        try await requireRequests(forProfile: profile)
        let result: SiloRequestsPage = try await decoded(["requests", "search"], query: [
            URLQueryItem(name: "q", value: term), URLQueryItem(name: "media_type", value: "all"),
            URLQueryItem(name: "page", value: String(page)),
        ], fresh: true, forProfile: profile)
        guard result.page == page else { throw SiloClientError.invalidResponse }
        return result
    }

    func requestWatchlist(forProfile profile: ProfileIdentity) async throws -> SiloRequestWatchlist {
        try await requireRequests(forProfile: profile)
        return try await decoded(["watchlist", "titles"], query: [URLQueryItem(name: "limit", value: "100")],
                                 fresh: true, forProfile: profile)
    }

    func discoverRequests(_ feed: SiloRequestDiscoverFeed, page: Int, forProfile profile: ProfileIdentity) async throws -> SiloRequestsPage {
        guard page > 0 else { throw SiloClientError.invalidItem }
        try await requireRequests(forProfile: profile)
        let result: SiloRequestsPage = try await decoded(["requests", "discover", feed.rawValue],
                                                       query: [URLQueryItem(name: "page", value: String(page))],
                                                       fresh: true, forProfile: profile)
        guard result.page == page else { throw SiloClientError.invalidResponse }
        return result
    }

    func requestTitle(_ id: SiloRequestTitle.ID, forProfile profile: ProfileIdentity) async throws -> SiloRequestTitle {
        guard id.tmdbID > 0 else { throw SiloClientError.invalidItem }
        try await requireRequests(forProfile: profile)
        let result: SiloRequestTitle = try await decoded(["requests", "detail", id.kind.rawValue, String(id.tmdbID)],
                                                       fresh: true, forProfile: profile)
        guard result.id == id else { throw SiloClientError.invalidResponse }
        return result
    }

    func openRequestLibraryTitle(_ id: SiloRequestTitle.ID, contentID: String, forProfile profile: ProfileIdentity) async throws -> SiloRequestLibraryOpening {
        guard validSiloLibraryContentID(contentID) != nil else { throw SiloClientError.invalidItem }
        let request = try await requestTitle(id, forProfile: profile)
        guard request.libraryContentID == contentID else { throw SiloRequestLibraryError.unavailable }

        let linked: SiloTitle
        do {
            linked = try await detail(id: contentID, fresh: true, forProfile: profile)
        } catch SiloClientError.http(403), SiloClientError.http(404) {
            throw SiloRequestLibraryError.unavailable
        }
        guard linked.id == contentID, linked.kind.rawValue == id.kind.rawValue else { throw SiloClientError.invalidResponse }
        return SiloRequestLibraryOpening(title: linked, profile: profile)
    }

    func verifiedCancellationRecord(_ entry: SiloRequestHistoryEntry, forProfile profile: ProfileIdentity) async throws -> SiloRequestHistoryEntry {
        struct Viewer: Decodable {
            let id: String

            private enum CodingKeys: String, CodingKey { case id }

            init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                guard let id = validatedSiloRequestID(try fields.identifier(forKey: .id)) else {
                    throw SiloClientError.invalidResponse
                }
                self.id = id
            }
        }

        guard entry.canCancel else { throw SiloClientError.invalidItem }
        try await requireRequests(forProfile: profile)
        let viewer: Viewer = try await decoded(["account", "me"], fresh: true, forProfile: profile)
        let record: SiloRequestHistoryEntry = try await decoded(["requests", entry.id], fresh: true, forProfile: profile)
        guard record.id == entry.id, record.titleID == entry.titleID else { throw SiloClientError.invalidResponse }
        guard record.requesterID == viewer.id else { throw SiloRequestCancellationError.notOwned }
        return record
    }

    private func requireRequests(forProfile profile: ProfileIdentity) async throws {
        guard try await requestsAvailable(forProfile: profile) else { throw SiloClientError.http(403) }
    }
}
