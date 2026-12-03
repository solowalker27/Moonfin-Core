import Foundation

struct ExternalChart: Identifiable, Hashable, Sendable {
    enum Source: String, Sendable {
        case tmdb = "tmdb_chart"
        case tmdbList = "tmdb"
        case letterboxd
        case discover = "tmdb_discover"
        case mdblist
        case justWatch = "justwatch"

        var usesMDBList: Bool { self == .mdblist || self == .justWatch }
        var needsDiscoverCharts: Bool { self == .discover || self == .justWatch }
    }

    enum Group: String, CaseIterable, Identifiable {
        case tmdb = "TMDB"
        case mdblist = "MDBList"
        case justWatch = "JustWatch"
        case letterboxd = "Letterboxd"

        var id: Self { self }
    }

    static let homeRowPrefix = "external-chart:"
    let id: String
    let title: String
    let source: Source
    let type: String
    var params: [String: String] = [:]
    var regional = false
    var sorting = ExternalHomeRow.Sort.original
    var order = ExternalHomeRow.Order.descending
    var showsUserRatings = false

    var homeRowID: String { Self.homeRowPrefix + id }
    var group: Group {
        switch source {
        case .tmdb, .tmdbList, .discover: .tmdb
        case .letterboxd: .letterboxd
        case .mdblist: .mdblist
        case .justWatch: .justWatch
        }
    }

    func parameters(region: String?) -> [String: String] {
        var parameters = params
        if regional, let region {
            let code = region.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if code.utf8.count == 2, code.utf8.allSatisfy({ (65...90).contains($0) }) {
                parameters["region"] = code
            }
        }
        return parameters
    }

    func isAvailable(_ status: ExternalChartsAvailability, kidsMode: KidsModePolicy) -> Bool {
        status.offers(source, kidsMode: kidsMode)
    }

    private static func tmdb(_ id: String, _ title: String, _ type: String) -> Self {
        Self(id: "tmdb_" + id, title: title, source: .tmdb, type: type)
    }

    private static func pick(_ id: String, _ title: String, _ type: String, regional: Bool = false) -> Self {
        Self(id: "tmdb_" + id, title: title, source: .discover, type: type, regional: regional)
    }

    private static func official(_ id: String, _ title: String, _ list: String, shows: Bool) -> Self {
        Self(id: "mdblist_" + id, title: title, source: .mdblist, type: "list",
             params: ["username": "official", "listname": list, "mediatype": shows ? "show" : "movie"])
    }

    static let catalog: [Self] = [
        tmdb("popular_movies", "Popular Movies", "movie/popular"),
        tmdb("top_rated_movies", "Top Rated Movies", "movie/top_rated"),
        tmdb("now_playing_movies", "Now Playing Movies", "movie/now_playing"),
        tmdb("upcoming_movies", "Upcoming Movies", "movie/upcoming"),
        tmdb("popular_tv", "Popular TV", "tv/popular"),
        tmdb("top_rated_tv", "Top Rated TV", "tv/top_rated"),
        tmdb("airing_today_tv", "Airing Today TV", "tv/airing_today"),
        tmdb("on_the_air_tv", "On The Air TV", "tv/on_the_air"),
        tmdb("trending_movie_daily", "Trending Movies (Daily)", "trending/movie/day"),
        tmdb("trending_movie_weekly", "Trending Movies (Weekly)", "trending/movie/week"),
        tmdb("trending_tv_daily", "Trending TV (Daily)", "trending/tv/day"),
        tmdb("trending_tv_weekly", "Trending TV (Weekly)", "trending/tv/week"),
        tmdb("trending_all_daily", "Trending All (Daily)", "trending/all/day"),
        tmdb("trending_all_weekly", "Trending All (Weekly)", "trending/all/week"),
        pick("korean_dramas", "Korean Dramas", "korean_dramas"),
        pick("anime", "Popular Anime", "anime"),
        pick("new_digital_movies", "New Digital Releases", "new_digital_movies", regional: true),
        pick("hidden_gems", "Hidden Gems", "hidden_gems"),
        pick("netflix", "Popular on Netflix", "provider_netflix", regional: true),
        pick("prime_video", "Popular on Prime Video", "provider_prime_video", regional: true),
        pick("disney_plus", "Popular on Disney+", "provider_disney_plus", regional: true),
        pick("hbo_max", "Popular on HBO Max", "provider_hbo_max", regional: true),
        pick("apple_tv", "Popular on Apple TV", "provider_apple_tv", regional: true),
        pick("paramount_plus", "Popular on Paramount+", "provider_paramount_plus", regional: true),
        official("most_watched_week_movies", "Most Watched Movies This Week", "most-watched-week", shows: false),
        official("most_watched_week_shows", "Most Watched Shows This Week", "most-watched-week", shows: true),
        official("most_watched_year_movies", "Most Watched Movies This Year", "most-watched", shows: false),
        official("most_watched_year_shows", "Most Watched Shows This Year", "most-watched", shows: true),
        official("anticipated_movies", "Most Anticipated Movies", "anticipated", shows: false),
        official("anticipated_shows", "Most Anticipated Shows", "anticipated", shows: true),
        official("streaming_charts_movies", "Streaming Chart Movies", "streaming-charts", shows: false),
        official("streaming_charts_shows", "Streaming Chart Shows", "streaming-charts", shows: true),
        Self(id: "justwatch_top_movies", title: "Top Streaming Movies Today", source: .justWatch, type: "movie", regional: true),
        Self(id: "justwatch_top_shows", title: "Top Streaming Shows Today", source: .justWatch, type: "show", regional: true),
    ]
}

struct ExternalChartsAvailability: Decodable, Sendable {
    let installed: Bool?
    let syncEnabled: Bool?
    let discoverCharts: Bool
    private(set) var tmdb: Bool
    private(set) var mdblist: Bool

    init(from decoder: any Decoder) throws {
        let values = try ExternalChartWire(decoder)
        installed = values.value("installed", as: Bool.self)
        syncEnabled = values.value("settingsSyncEnabled", as: Bool.self)
        discoverCharts = values.value("discoverChartsSupported", as: Bool.self) == true
        tmdb = values.value("tmdbAvailable", as: Bool.self) == true
        mdblist = values.value("mdblistAvailable", as: Bool.self) == true
    }

    func offers(_ source: ExternalChart.Source, kidsMode: KidsModePolicy) -> Bool {
        guard kidsMode.allows(.requests), installed != false, syncEnabled != false,
              !source.needsDiscoverCharts || discoverCharts else { return false }
        return source.usesMDBList ? mdblist : tmdb
    }

    func addingPersonalKeys(_ keys: ExternalChartProfileKeys) -> Self {
        var available = self
        available.tmdb = available.tmdb || keys.tmdb
        available.mdblist = available.mdblist || keys.mdblist
        return available
    }
}

struct ExternalChartProfileKeys: Decodable {
    let tmdb: Bool
    let mdblist: Bool

    init(from decoder: any Decoder) throws {
        let values = try ExternalChartWire(decoder)
        tmdb = Self.hasKey(values.value("tmdbApiKey", as: String.self))
        mdblist = Self.hasKey(values.value("mdblistApiKey", as: String.self))
    }

    private static func hasKey(_ key: String?) -> Bool {
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !key.isEmpty && key.lowercased() != "null"
    }
}

struct ExternalChartPage {
    let entries: [ExternalChartTitle]
    let pageSize: Int
    private(set) var count: Int

    init(entries: [ExternalChartTitle], pageSize: Int = 24) {
        self.entries = entries
        self.pageSize = max(1, pageSize)
        count = min(max(1, pageSize), entries.count)
    }

    var visible: ArraySlice<ExternalChartTitle> { entries.prefix(count) }
    var canLoadMore: Bool { count < entries.count }

    mutating func loadMore() { count += min(pageSize, entries.count - count) }
}
