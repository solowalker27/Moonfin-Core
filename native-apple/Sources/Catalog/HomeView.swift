import SwiftUI

struct HomeView: View {
    private typealias ActivityRow = CombinedHomeActivityPaging.Row

    private struct RecommendationLoad: Hashable {
        let options: HomeRecommendationOptions
        let revision: Int
        let enabled: Bool
        let extendedViewerRevision: UUID?
    }

    private struct RecommendationReturn {
        let load: RecommendationLoad
        let row: String
        let itemID: String
        var ready = false
    }

    private struct RewatchLoad: Hashable {
        let options: RewatchOptions
        let revision: Int
        let enabled: Bool
        let honorsLibraryVisibility: Bool
    }

    #if os(tvOS)
    private struct RewatchDetailsReturn {
        let load: RewatchLoad
        let profileRevision: UUID
        let itemID: String
        var ready = false
    }
    #endif

    private struct CustomLoad: Equatable {
        let session: ServerSession?
        let rows: [HomeCustomRow]
        let linkedCollectionOwners: [ServerSession]
        let revision: Int
        let discoveredCollectionOptions: HomeLibraryListRowOptions?
        let discoveredPlaylistOptions: HomeLibraryListRowOptions?
        let discoveredGenreOptions: FederatedHomeGenres.Options?
        let discoveredProfileRevision: UUID?
        let showsDiscoveredCollectionEpisodes: Bool
        let showsDiscoveredPlaylistEpisodes: Bool

        func genreScope(for row: HomeCustomRow) -> HomeGenreShelfPaging.Scope? {
            guard case .discoveredGenre(let genreID, let mediaScope) = row.source,
                  let session, let discoveredProfileRevision, let discoveredGenreOptions,
                  discoveredGenreOptions.videoScope == mediaScope else { return nil }
            return .init(session: session, profileRevision: discoveredProfileRevision,
                         genreID: genreID, options: discoveredGenreOptions)
        }

        func owner(for row: HomeCustomRow) -> ServerSession? {
            guard let owner = row.linkedCollectionAccountID else { return session }
            return linkedCollectionOwners.first { $0.accountID == owner }
        }
    }

    private struct LibraryListDiscoveryLoad: Equatable {
        let kind: LibraryListKind
        let session: ServerSession
        let profileRevision: UUID
        let revision: Int
    }

    private struct GenreDiscoveryLoad: Equatable {
        let session: ServerSession
        let profileRevision: UUID
        let revision: Int
        let scope: GenreScope
    }

    private struct LinkedCollectionLoad: Equatable {
        let origin: LibraryListDiscoveryLoad
        let owners: [ServerSession]
    }

    private struct SupplementLoad: Equatable {
        let session: ServerSession
        let sections: Set<HomeSupplement>
        let favoriteOptions: HomeFavoriteRowOptions?
        let favoriteScopes: [HomeSupplement: HomeFavoriteShelfScope]
    }

    private struct LibraryListShelfLoad: Equatable {
        let kind: LibraryListKind
        let session: ServerSession
        let profileRevision: UUID
        let revision: Int
        let options: HomeLibraryListRowOptions
    }

    private struct FederatedActivityLoad: Equatable {
        let sources: [ServerSession]
        let revision: Int
    }

    private struct ListeningLoad: Equatable {
        let session: ServerSession
        let profileRevision: UUID
        let homeRevision: Int
        let sharedSources: [ServerSession]
    }

    private struct LiveTVHomeLoad: Equatable {
        let scope: HomeLiveTV.Scope
        let options: HomeLiveTV.Options
        let homeRevision: Int
        let refresh: Int
    }

    private struct FeaturedExternalLoad: Equatable {
        let context: MoonbaseFeatureContext
        let charts: [ExternalChart]
        let location: ExternalChartLocation
    }

    private struct FeaturedReleaseLoad: Equatable {
        let session: ServerSession
        let seriesIDs: [String]
        let days: NativeMediaBarSourceSettings.ReleaseDays
        let revision: Int
    }

    private struct FeaturedRatingsLoad: Equatable {
        let context: MoonbaseFeatureContext
        let titles: [MediaBarMDBListClient.Title]
        let sources: [NativeMediaBarRatingSource]
        let sourceRevision: UUID?
        let revision: Int
    }

    private struct FeaturedSourceLoad: Equatable {
        let session: ServerSession
        let settings: NativeMediaBarSourceSettings
        let hidesWatched: Bool
        let revision: Int
        let external: FeaturedExternalLoad?
    }

    private enum RecentHomeSection: Hashable {
        case added, released
    }

    private struct FederatedLatestLoad: Equatable {
        let activity: FederatedActivityLoad
        let options: FederatedHomeLatest.Options
        let kind: FederatedHomeLatest.Kind
    }

    private struct FederatedLatestPage {
        let id: UUID
        let section: RecentHomeSection
        let task: Task<Void, Never>
    }

    private struct GenreLoad: Equatable {
        let sources: [ServerSession]
        let options: FederatedHomeGenres.Options
        let revision: Int
    }

    private struct StudioLoad: Equatable {
        let sources: [ServerSession]
        let options: HomeStudioShelf.Options
        let revision: Int
        let profileRevision: UUID?

        func matchesShelf(_ other: StudioLoad) -> Bool {
            sources == other.sources && options == other.options && profileRevision == other.profileRevision
        }
    }

    private struct StudioFocusReturn {
        let id: FederatedSearch.Hit.ID
        let load: StudioLoad
        var ready = false
    }

    #if os(tvOS)
    private struct LocalHomeEpisodeScope: Equatable {
        let row: String
        let session: ServerSession
        let profileRevision: UUID
        var favoriteShelf: HomeFavoriteShelfScope? = nil
    }

    private struct LocalHomeEpisodeSelection {
        let scope: LocalHomeEpisodeScope
        let episodeID: String
        let seriesID: String
    }

    private struct LocalHomeCardReturn {
        let scope: LocalHomeEpisodeScope
        let itemID: String
        var expectedSeriesID: String? = nil
        var ready: Bool
    }

    private struct LatestMovieScope: Equatable {
        let row: String
        let session: ServerSession
        let profileRevision: UUID
    }

    private enum LocalHomeCardScope: Equatable {
        case shelf(HomeFavoriteShelfScope)
        case latest(LatestMovieScope)
    }

    private struct LocalScopedCard {
        let scope: LocalHomeCardScope
        let id: String
    }
    #endif

    private struct LatestLibraryFocusReturn {
        let row: String
        let profileRevision: UUID
        var ready = false
    }

    private struct ReleaseLoad: Equatable {
        let context: MoonbaseFeatureContext
        let window: ReleaseCalendarWindow
        let sources: Set<ReleaseCalendarClient.Source>
        let unmonitored: Bool
        let hidesSpoilers: Bool
    }

    private struct SeasonalSeerrDenial: Equatable {
        let context: MoonbaseFeatureContext
        let id = UUID()
    }

    private struct GameLoad: Equatable {
        let context: MoonbaseFeatureContext
        let shelves: [HomeGameShelf]
    }

    private struct RowImageSyncLoad: Equatable {
        let context: MoonbaseFeatureContext
        let changes: [String: MoonbaseHomeRowImages.Change]
        let retry: Int
    }

    private struct SeasonalSyncLoad: Equatable {
        let context: MoonbaseFeatureContext
        let changes: MoonbaseSeasonalPreferences
        let retry: Int
    }

    let catalog: CatalogModel
    let accounts: Accounts
    let allowsFeaturedRotation: Bool
    let open: (MediaItem) -> Void
    let playLiveTV: (_ item: LiveTVItem, _ origin: ServerSession, _ isLive: Bool, _ resumeTicks: Int64) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(\.catalogIsAtRoot) private var atCatalogRoot
    @Environment(\.catalogPlayFromHome) private var catalogPlayFromHome
    @Environment(\.catalogOpenFullDetails) private var catalogOpenFullDetails
    @Environment(\.calendar) private var calendar
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale

    #if os(iOS) || os(tvOS)
    private var homeAvailabilityScope: HomeAvailabilityRecovery.Scope? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard scenePhase == .active,
              allowsFeaturedRotation, atCatalogRoot, !editingLayout, !kidsModePolicy.enabled,
              let owner = catalog.server?.session, owner.kind == .jellyfin, owner == accounts.active else { return nil }
        #if os(tvOS)
        guard !owner.token.isEmpty else { return nil }
        #endif
        return .init(session: owner, profileRevision: accounts.activeProfileRevision)
    }
    #endif

    @AppStorage(SeerrDiscoveryPreferences.storageKey) private var seerrDiscoveryData = Data()
    @AppStorage(HomeVisibility.storageKey) private var hiddenTitles = Data()
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @AppStorage(LiveTVChannelSortPreferences.storageKey) private var channelSortData = Data()
    @AppStorage(NativeHomeRowsStyle.storageKey) private var rowStyle = NativeHomeRowsStyle.classic
    @AppStorage(NativeMediaBarPreferences.storageKey) private var mediaBarData = Data()
    @AppStorage(ReleaseCalendarPreferences.storageKey) private var calendarPreferencesData = Data()
    @AppStorage("calendarIncludeUnmonitored") private var includesUnmonitoredReleases = false
    @AppStorage("calendarSpoilerSafe") private var hidesReleaseSpoilers = false
    @AppStorage("mergeOpenServerLibraries") private var mergeOpenServerLibraries = false
    @State private var demoVisibility = HomeVisibility()
    @State private var featuredSelection = FeaturedMediaBarSelection()
    @State private var featuredSource: (FeaturedSourceLoad, [NativeMediaBarSlide])?
    @State private var featuredOutsideTitle: NativeMediaBarSlide?
    @State private var featuredReleases: (FeaturedReleaseLoad, [String: NativeMediaBarReleaseBadge])?
    @State private var featuredRatings: (FeaturedRatingsLoad, [MediaBarMDBListClient.Title: MediaBarMDBListClient.Scores])?
    @State private var editingLayout = false
    @State private var refreshingHome = false
    @State private var activityPaging: [ActivityRow: CombinedHomeActivityPaging] = [:]
    #if os(tvOS)
    @State private var automaticHiddenActivityRequests: [ActivityRow: Int] = [:]
    @State private var jellyfinActivityPageTasks: [ActivityRow: Task<Void, Never>] = [:]
    #endif
    @State private var listeningResult: (ListeningLoad, HomeListeningPage)?
    @State private var sharedListeningResult: (ListeningLoad, FederatedHomeActivity.Snapshot)?
    @State private var listeningPageTask: Task<Void, Never>?
    @State private var listeningPageFailed = false
    @State private var liveTVResult: (LiveTVHomeLoad, HomeLiveTV.Snapshot)?
    @State private var onNowSelection: HomeOnNow.Selection?
    @State private var liveTVWatch: HomeLiveTV.Watch?
    @State private var liveTVWatchUnavailable = false
    @State private var liveTVRefresh = 0
    @State private var supplements: [HomeSupplement: [MediaItem]] = [:]
    @State private var favoriteShelfPaging: [HomeSupplement: HomeFavoriteShelfPaging] = [:]
    @State private var favoriteShelfPageTasks: [HomeSupplement: Task<Void, Never>] = [:]
    #if os(tvOS)
    @State private var openingEpisodeSeries = false
    @State private var markingEpisodeWatched = false
    @State private var failedEpisodeWatch: LocalHomeEpisodeSelection?
    @State private var unavailableEpisodeSeries: LocalHomeEpisodeSelection?
    @State private var localHomeCardReturn: LocalHomeCardReturn?
    @State private var pendingFavoriteChange: LocalHomeCardScope?
    @State private var failedFavoriteChange: LocalScopedCard?
    @State private var localScopedCardFocus: LocalScopedCard?
    @State private var homeCardPlaybackReturn: LocalScopedCard?
    #endif
    @State private var linkedFavoriteResults: [HomeSupplement: LinkedFavorites.Snapshot] = [:]
    @State private var linkedFavoritePages: [HomeSupplement: Task<Void, Never>] = [:]
    @State private var linkedFavoriteFocus: [HomeSupplement: FederatedSearch.Hit.ID] = [:]
    @State private var sortedLibraryListShelves: [LibraryListKind: (load: LibraryListShelfLoad, items: [MediaItem])] = [:]
    @State private var recommendationSnapshot: (load: RecommendationLoad, rows: [HomeRecommendationShelf])?
    @State private var recommendationReturn: RecommendationReturn?
    #if os(iOS) || os(tvOS)
    @State private var shelfHomePosition = ScrollPosition(idType: String.self)
    #endif
    @State private var rewatchItems: [MediaItem] = []
    #if os(tvOS)
    @State private var rewatchLoadedFor: RewatchLoad?
    @State private var rewatchDetailsReturn: RewatchDetailsReturn?
    #endif
    @State private var customItems: [String: (owner: ServerSession, source: HomeCustomRow.Source, items: [MediaItem])] = [:]
    @State private var genreShelfPaging: [String: HomeGenreShelfPaging] = [:]
    @State private var genreShelfPageTasks: [String: Task<Void, Never>] = [:]
    @State private var customItemsOwner: ServerSession?
    @State private var completedCustomLoad: CustomLoad?
    @State private var discoveredLibraryLists: [LibraryListKind: (load: LibraryListDiscoveryLoad, rows: [HomeCustomRow])] = [:]
    @State private var linkedCollections: (origin: LibraryListDiscoveryLoad,
                                           rows: [String: (owner: ServerSession, rows: [HomeCustomRow])])?
    @State private var discoveredGenres: (load: GenreDiscoveryLoad, rows: [HomeCustomRow])?
    @State private var customGenre: HomeCustomRow?
    @State private var seerrHome = SeerrManagedHome()
    @State private var externalCharts = ExternalChartHome()
    @State private var seasonalResult: (SeasonalHomeQuery, SeasonalHomeRow)?
    @State private var seasonalSeerrDenial: SeasonalSeerrDenial?
    @State private var gamesHome = HomeGameShelves()
    @State private var releaseAvailability: (MoonbaseFeatureContext, ReleaseCalendarAvailability)?
    @State private var releaseResult: (ReleaseLoad, [ReleaseCalendarEntry], [String: ReleaseCalendarSeriesProgress])?
    @State private var federatedResume: (sources: [ServerSession], snapshot: FederatedHomeActivity.Snapshot)?
    @State private var federatedNextUp: (sources: [ServerSession], snapshot: FederatedHomeActivity.Snapshot)?
    @State private var recentShelves: [RecentHomeSection: (request: FederatedLatestLoad, rows: [FederatedHomeLatest.Row])] = [:]
    @State private var federatedLatestPages: [String: FederatedLatestPage] = [:]
    @State private var foreignActivitySelection: FederatedSearch.TitleSelection?
    #if os(tvOS)
    @State private var federatedActivityFocusTarget: FederatedSearch.Hit.ID?
    #endif
    @State private var genreResult: (GenreLoad, FederatedHomeGenres.Snapshot)?
    @State private var genrePage: Task<Void, Never>?
    @State private var studioResult: (StudioLoad, [HomeStudioShelf.Card])?
    @State private var studioFocusReturn: StudioFocusReturn?
    @State private var latestLibraryFocusReturn: LatestLibraryFocusReturn?
    @State private var rowImageSyncRetry = 0
    @State private var seasonalSyncRetry = 0

    private var accountID: String { catalog.server?.session.accountID ?? "demo" }
    private var visibility: HomeVisibility { catalog.isDemo ? demoVisibility : HomeVisibility(data: hiddenTitles) }

    private var jellyfinNextUpVisibility: HomeVisibility? {
        #if os(tvOS)
        catalog.server?.session.kind == .jellyfin ? visibility : nil
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && catalog.server?.session.kind == .jellyfin && allowsActivityAction
            ? visibility : nil
        #else
        nil
        #endif
    }

    private var allowsJellyfinNextUpDismissal: Bool {
        #if os(tvOS)
        jellyfinNextUpVisibility != nil && allowsActivityAction
        #else
        false
        #endif
    }
    private var layout: HomeLayout { HomeLayout(data: layoutData) }

    private var cardPresentation: HomeCardPresentation? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard let owner = catalog.server?.session, owner.kind == .jellyfin, !owner.token.isEmpty,
              owner == accounts.active else { return nil }
        return layout.cardPresentation(accountID: owner.accountID)
    }
    private var mediaBarMode: NativeMediaBarMode { NativeMediaBarPreferences(data: mediaBarData).mode(for: accountID) }
    private var mediaBarHeight: CGFloat? { mediaBarMode.cardHeight(relativeTo: heroHeight) }
    private var featuredSourceSettings: NativeMediaBarSourceSettings? {
        NativeMediaBarPreferences(data: mediaBarData).sourceSettings(for: accountID)
    }

    private var featuredSourceLoad: FeaturedSourceLoad? {
        guard let settings = featuredSourceSettings, let session = catalog.server?.session,
              accounts.active == session, !kidsModePolicy.enabled, mediaBarMode != .off,
              layout.isEnabled(row: HomeLayout.featured, accountID: accountID) else { return nil }
        let external: FeaturedExternalLoad?
        if !settings.externalChartIDs.isEmpty, let context = discoverContext {
            let candidates = ExternalChart.catalog + layout.externalRows(accountID: accountID).map(\.chart)
            external = FeaturedExternalLoad(context: context, charts: candidates, location: ExternalChartLocation(locale))
        } else {
            external = nil
        }
        return FeaturedSourceLoad(session: session, settings: settings,
                                  hidesWatched: settings.source.isDated && layout.latestOptions(accountID: accountID).hidesWatched,
                                  revision: max(1, catalog.homeRevision), external: external)
    }

    private var featuredTitles: [NativeMediaBarSlide] {
        guard featuredSourceSettings != nil else { return catalog.featuredTitles.map(NativeMediaBarSlide.local) }
        guard let featuredSourceLoad, let featuredSource, featuredSource.0 == featuredSourceLoad else { return [] }
        return featuredSource.1
    }

    private var featuredReleaseLoad: FeaturedReleaseLoad? {
        guard allowsFeaturedRotation, atCatalogRoot, !kidsModePolicy.enabled, mediaBarMode.supportsReleaseBadges,
              layout.isEnabled(row: HomeLayout.featured, accountID: accountID),
              NativeMediaBarPreferences(data: mediaBarData).showsReleaseBadges(for: accountID),
              let session = catalog.server?.session, accounts.active == session else { return nil }
        let ids = NativeMediaBarReleaseBadge.seriesIDs(in: featuredTitles)
        guard !ids.isEmpty else { return nil }
        return FeaturedReleaseLoad(session: session, seriesIDs: ids, days: featuredSourceSettings?.releaseDays ?? .thirty,
                                   revision: max(1, catalog.homeRevision))
    }

    private var featuredReleaseBadges: [String: NativeMediaBarReleaseBadge] {
        guard let featuredReleaseLoad, let featuredReleases, featuredReleases.0 == featuredReleaseLoad else { return [:] }
        return featuredReleases.1
    }

    private var featuredRatingsLoad: FeaturedRatingsLoad? {
        guard allowsFeaturedRotation, atCatalogRoot, scenePhase == .active, !kidsModePolicy.enabled,
              mediaBarMode.supportsRatings, layout.isEnabled(row: HomeLayout.featured, accountID: accountID),
              let session = catalog.server?.session, accounts.active == session,
              let context = accounts.featureMoonbaseContext(for: session) else { return nil }
        let options = NativeMediaBarPreferences(data: mediaBarData).ratingPresentation(for: accountID)
        guard options.requestsAdditionalScores else { return nil }
        var seen = Set<MediaBarMDBListClient.Title>()
        let titles = featuredTitles.compactMap(MediaBarMDBListClient.Title.init).filter { seen.insert($0).inserted }
        guard !titles.isEmpty else { return nil }
        return FeaturedRatingsLoad(context: context, titles: titles, sources: options.sources,
                                   sourceRevision: options.sourceRevision, revision: max(1, catalog.homeRevision))
    }

    private var featuredRatingScores: [MediaBarMDBListClient.Title: MediaBarMDBListClient.Scores] {
        guard let featuredRatingsLoad, let featuredRatings, featuredRatings.0 == featuredRatingsLoad else { return [:] }
        return featuredRatings.1
    }

    private var pinnedLibraries: [MediaItem] { layout.pinned(in: catalog.libraries, accountID: accountID) }

    private var mergesActivity: Bool {
        !kidsModePolicy.enabled && layout.mergesContinueWatchingAndNextUp(accountID: accountID)
    }

    private var allowsActivityAction: Bool {
        guard let session = catalog.server?.session, accounts.active == session, !kidsModePolicy.enabled else { return false }
        return true
    }

    private var playsActivityOnSelect: Bool {
        allowsActivityAction && layout.activityDefaultAction(accountID: accountID) == .play
    }

    private var localNextUpWindow: HomeNextUpWindow {
        layout.nextUpWindow(accountID: accountID)
    }

    private var liveTVScope: HomeLiveTV.Scope? {
        HomeLiveTV.scope(session: catalog.server?.session, accounts: accounts)
    }

    private var liveTVOptions: HomeLiveTV.Options {
        .init(showsHub: layout.isEnabled(row: HomeLayout.liveTV, accountID: accountID),
              showsStandalone: layout.isEnabled(row: HomeLayout.onNow, accountID: accountID))
    }

    private var liveTVLoad: LiveTVHomeLoad? {
        guard scenePhase == .active, atCatalogRoot, onNowSelection == nil,
              let scope = liveTVScope, liveTVOptions.isEnabled, catalog.homeRevision > 0 else { return nil }
        return .init(scope: scope, options: liveTVOptions, homeRevision: catalog.homeRevision, refresh: liveTVRefresh)
    }

    private var liveTVSnapshot: HomeLiveTV.Snapshot? {
        guard let (request, snapshot) = liveTVResult, request.scope == liveTVScope,
              request.options == liveTVOptions else { return nil }
        return snapshot
    }

    private var listeningLoad: ListeningLoad? {
        guard !kidsModePolicy.enabled, layout.isEnabled(row: HomeLayout.resumeAudio, accountID: accountID),
              catalog.homeRevision > 0, let session = catalog.server?.session, accounts.active == session,
              HomeListeningPage.supports(session.kind), !session.token.isEmpty else { return nil }
        let sources = federatedActivitySources.filter { HomeListeningPage.supports($0.kind) && !$0.token.isEmpty }
        return ListeningLoad(session: session, profileRevision: accounts.activeProfileRevision, homeRevision: catalog.homeRevision,
                             sharedSources: sources.count > 1 ? sources : [])
    }

    private var sharedListeningHits: [FederatedSearch.Hit] {
        guard let (request, snapshot) = sharedListeningResult, request == listeningLoad else { return [] }
        return snapshot.visible(to: request.sharedSources, visibility: visibility)
    }

    private var listeningSnapshot: HomeListeningPage? {
        guard let (request, snapshot) = listeningResult, request == listeningLoad else { return nil }
        return snapshot
    }

    private var localResumeItems: [MediaItem] {
        let items = catalog.shelves.first { $0.id == HomeLayout.resume }?.items ?? []
        return visibility.continueWatching(items, accountID: accountID)
    }

    private var nextUpForCombinedShelf: [MediaItem] {
        visibility.continueWatching(catalog.homeNextUp, accountID: accountID)
    }

    private func canHideFromContinueWatching(_ item: MediaItem) -> Bool {
        !mergesActivity || currentActivityPaging(for: .combined)?.resumeIDs.contains(item.id) == true
            || localResumeItems.contains { $0.id == item.id }
            || federatedResumeHits.contains { $0.session == catalog.server?.session && $0.item.id == item.id }
    }

    private var activityPagingScopes: [ActivityRow: CombinedHomeActivityPaging.Scope] {
        guard federatedActivitySources.isEmpty, catalog.homeRevision > 0,
              let session = catalog.server?.session, session == accounts.active, !session.token.isEmpty,
              CombinedHomeActivityPaging.supports(session.kind) else { return [:] }
        let rows: [ActivityRow]
        if mergesActivity {
            rows = [.combined]
        } else {
            #if os(tvOS)
            guard session.kind == .jellyfin, !kidsModePolicy.enabled else { return [:] }
            rows = [.standaloneResume, .standaloneNextUp]
            #else
            return [:]
            #endif
        }
        return Dictionary(uniqueKeysWithValues: rows.filter {
            layout.isEnabled(row: $0.shelfID, accountID: accountID)
        }.map { row in
            let includesNextUp = row != .standaloneResume
            return (row, .init(session: session, homeRevision: catalog.homeRevision,
                               nextUpCutoff: includesNextUp ? catalog.homeNextUpCutoff : nil,
                               nextUpWindowRevision: includesNextUp ? catalog.homeNextUpWindowRevision : 0, row: row))
        })
    }

    private func currentActivityPaging(for row: ActivityRow) -> CombinedHomeActivityPaging? {
        guard let paging = activityPaging[row], paging.scope == activityPagingScopes[row] else { return nil }
        return paging
    }

    private func visibleActivityItems(_ paging: CombinedHomeActivityPaging) -> [MediaItem] {
        switch paging.scope.row {
        case .combined, .standaloneResume:
            return visibility.continueWatching(paging.items, accountID: accountID)
        case .standaloneNextUp:
            return paging.items.filter {
                !paging.resumeIDs.contains($0.id) && visibility.showsInNextUp($0, accountID: accountID)
            }
        }
    }

    private func canPageFilteredActivity(_ paging: CombinedHomeActivityPaging, visible: [MediaItem]) -> Bool {
        #if os(tvOS)
        paging.scope.session.kind == .jellyfin && paging.canLoadMore && !paging.items.isEmpty && visible.isEmpty
        #else
        false
        #endif
    }

    #if os(tvOS)
    private var automaticallyPagedActivityRows: Set<ActivityRow> {
        guard atCatalogRoot, !catalog.loadingHome else { return [] }
        // A long hidden prefix leaves Load More available after the automatic budget is used.
        return Set(activityPagingScopes.keys.filter { row in
            guard automaticHiddenActivityRequests[row, default: 0] < 3,
                  let paging = currentActivityPaging(for: row), paging.request == nil, !paging.hasFailure else { return false }
            return canPageFilteredActivity(paging, visible: visibleActivityItems(paging))
        })
    }
    #endif

    private func activityPagingRequest(for row: ActivityRow) -> CombinedHomeActivityPaging.Request? {
        guard !catalog.loadingHome, atCatalogRoot else { return nil }
        return currentActivityPaging(for: row)?.request
    }

    private var observedActivityPagingRequest: CombinedHomeActivityPaging.Request? {
        let request = activityPagingRequest(for: .combined)
        #if os(tvOS)
        if request?.scope.session.kind == .jellyfin { return nil }
        #endif
        return request
    }

    private func loadMoreActivity(_ row: ActivityRow) {
        guard !catalog.loadingHome, atCatalogRoot, currentActivityPaging(for: row) != nil else { return }
        #if os(tvOS)
        if let request = activityPaging[row]?.start(), request.scope.session.kind == .jellyfin {
            // Loading placeholders can be rebuilt while the raw cursor request is still in flight.
            jellyfinActivityPageTasks[row] = Task { await loadActivityPage(request) }
        }
        #else
        _ = activityPaging[row]?.start()
        #endif
    }

    private func cancelActivityPaging(_ row: ActivityRow) {
        #if os(tvOS)
        jellyfinActivityPageTasks.removeValue(forKey: row)?.cancel()
        #endif
        activityPaging[row]?.cancel()
    }

    private func cancelActivityPaging() {
        for row in activityPaging.keys { cancelActivityPaging(row) }
    }

    private func updateActivityPaging(_ scopes: [ActivityRow: CombinedHomeActivityPaging.Scope]) {
        for row in Set(activityPaging.keys).union(scopes.keys) where activityPaging[row]?.scope != scopes[row] {
            cancelActivityPaging(row)
            #if os(tvOS)
            automaticHiddenActivityRequests[row] = nil
            #endif
            activityPaging[row] = scopes[row].map {
                CombinedHomeActivityPaging(scope: $0, resume: catalog.homeResumePage, nextUp: catalog.homeNextUpPage)
            }
        }
    }

    private func observeActivityPaging<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: activityPagingScopes, initial: true) { _, scopes in
                updateActivityPaging(scopes)
            }
        #if os(tvOS)
            .onChange(of: automaticallyPagedActivityRows, initial: true) { _, rows in
                for row in rows {
                    automaticHiddenActivityRequests[row, default: 0] += 1
                    loadMoreActivity(row)
                }
            }
        #endif
    }

    private func loadActivityPage(_ request: CombinedHomeActivityPaging.Request?) async {
        guard !Task.isCancelled, let request else { return }
        let row = request.scope.row
        guard request == activityPagingRequest(for: row) else { return }
        let pages = await CombinedHomeActivityPaging.load(request)
        guard !Task.isCancelled, request == activityPagingRequest(for: row) else { return }
        activityPaging[row]?.finish(request, pages: pages, currentScope: activityPagingScopes[row])
        #if os(tvOS)
        if request.scope.session.kind == .jellyfin { jellyfinActivityPageTasks[row] = nil }
        #endif
    }

    private var combinedLocalItems: [MediaItem] {
        if let paging = currentActivityPaging(for: .combined) { return visibleActivityItems(paging) }
        return CombinedHomeActivity.titles(resume: localResumeItems, nextUp: nextUpForCombinedShelf)
    }

    private var federatedActivitySources: [ServerSession] {
        guard !kidsModePolicy.enabled, mergeOpenServerLibraries,
              let active = catalog.server?.session, accounts.active == active else { return [] }
        let sources = accounts.federatedSearchSources
        return sources.count > 1 ? sources : []
    }

    private func federatedActivityLoad(for row: String) -> FederatedActivityLoad? {
        let sources = federatedActivitySources
        let visibilityRow = mergesActivity ? HomeLayout.resume : row
        guard !sources.isEmpty, layout.isEnabled(row: visibilityRow, accountID: accountID) else { return nil }
        return FederatedActivityLoad(sources: sources, revision: max(1, catalog.homeRevision))
    }

    private var federatedResumeHits: [FederatedSearch.Hit] {
        guard let sources = federatedActivityLoad(for: HomeLayout.resume)?.sources,
              let federatedResume, federatedResume.sources == sources else { return [] }
        return federatedResume.snapshot.visible(to: sources, visibility: visibility)
    }

    private func federatedNextUpHits(excluding continuing: [FederatedSearch.Hit]) -> [FederatedSearch.Hit] {
        guard let sources = federatedActivityLoad(for: HomeLayout.nextUp)?.sources,
              let federatedNextUp, federatedNextUp.sources == sources else { return [] }
        return federatedNextUp.snapshot.visible(to: sources, visibility: mergesActivity ? visibility : nil,
                                               nextUpVisibility: jellyfinNextUpVisibility,
                                               excluding: Set(continuing.map(\.id)))
    }

    private var federatedActivityShelves: [String: [FederatedSearch.Hit]] {
        let resume = federatedResumeHits
        if !mergesActivity {
            let nextUp = federatedNextUpHits(excluding: resume)
            return [HomeLayout.resume: resume, HomeLayout.nextUp: nextUp].filter { !$0.value.isEmpty }
        }
        guard !federatedActivitySources.isEmpty, let active = catalog.server?.session else { return [:] }
        let nextUp = federatedNextUpHits(excluding: [])
        func includingLocal(_ hits: [FederatedSearch.Hit], local: [MediaItem]) -> [FederatedSearch.Hit] {
            if hits.contains(where: { $0.session == active }) { return hits }
            return hits + local.map { FederatedSearch.Hit(session: active, item: $0) }
        }
        let combined = CombinedHomeActivity.hits(resume: includingLocal(resume, local: localResumeItems),
                                                  nextUp: includingLocal(nextUp, local: nextUpForCombinedShelf))
        return combined.isEmpty ? [:] : [HomeLayout.resume: combined]
    }

    private func recentLoad(for section: RecentHomeSection) -> FederatedLatestLoad? {
        guard !kidsModePolicy.enabled, let active = catalog.server?.session, accounts.active == active else { return nil }
        let options = layout.latestOptions(accountID: accountID)
        let row = section == .added ? HomeLayout.latest : HomeLayout.recentlyReleased
        guard layout.isEnabled(row: row, accountID: accountID) else { return nil }

        let sharedSources = federatedActivitySources
        if section == .added && sharedSources.isEmpty && options == .init() { return nil }
        let sources = sharedSources.isEmpty ? [active] : sharedSources
        let activity = FederatedActivityLoad(sources: sources, revision: max(1, catalog.homeRevision))
        let kind: FederatedHomeLatest.Kind = section == .added ? .added
            : .recentlyReleased(layout.recentlyReleasedSeriesType(accountID: accountID))
        return .init(activity: activity, options: options, kind: kind)
    }

    private func currentRecentShelves(for section: RecentHomeSection) -> [FederatedHomeLatest.Row]? {
        guard let current = recentLoad(for: section), let loaded = recentShelves[section],
              loaded.request.activity.sources == current.activity.sources,
              loaded.request.options == current.options, loaded.request.kind == current.kind else { return nil }
        return loaded.rows
    }

    private var sharedLatestRows: [FederatedHomeLatest.Row]? { currentRecentShelves(for: .added) }

    private var allowsGenreShelf: Bool {
        !allowsLibraryListDiscovery || layout.discoversGenreRows(accountID: accountID)
    }

    private var genreLoad: GenreLoad? {
        guard !kidsModePolicy.enabled, allowsGenreShelf, layout.isEnabled(row: HomeLayout.genres, accountID: accountID),
              let source = catalog.server?.session, accounts.active == source else { return nil }
        let sources = federatedActivitySources
        return GenreLoad(sources: sources.isEmpty ? [source] : sources, options: layout.genreOptions(accountID: accountID),
                         revision: catalog.homeRevision)
    }

    private var genreSnapshot: FederatedHomeGenres.Snapshot? {
        guard let genreResult, genreResult.0 == genreLoad else { return nil }
        return genreResult.1
    }

    private var studioLoad: StudioLoad? {
        guard !kidsModePolicy.enabled, layout.isEnabled(row: HomeLayout.studios, accountID: accountID),
              let active = catalog.server?.session, accounts.active == active else { return nil }
        #if os(tvOS)
        if active.kind == .jellyfin, !layout.displaysStudioRow(accountID: accountID) { return nil }
        let profileRevision = active.kind == .jellyfin ? accounts.activeProfileRevision : nil
        #else
        let profileRevision: UUID? = nil
        #endif
        let shared = federatedActivitySources
        return StudioLoad(sources: shared.isEmpty ? [active] : shared,
                          options: layout.studioOptions(accountID: accountID), revision: catalog.homeRevision,
                          profileRevision: profileRevision)
    }

    private var studioCards: [HomeStudioShelf.Card] {
        guard let studioResult, let load = studioLoad,
              studioResult.0 == load || (load.profileRevision != nil && load.matchesShelf(studioResult.0)) else { return [] }
        return studioResult.1
    }

    private var studioReturnFocus: Binding<FederatedSearch.Hit.ID?>? {
        guard studioLoad?.profileRevision != nil else { return nil }
        return Binding {
            guard atCatalogRoot, let target = studioFocusReturn, target.ready,
                  studioLoad?.matchesShelf(target.load) == true else { return nil }
            return target.id
        } set: { target in
            if target == nil { studioFocusReturn = nil }
        }
    }

    private func openHomeStudio(_ hit: FederatedSearch.Hit) {
        if atCatalogRoot, hit.session == accounts.active, hit.session == catalog.server?.session,
           let load = studioLoad, load.profileRevision != nil {
            studioFocusReturn = .init(id: hit.id, load: load)
        }
        openFederatedHomeHit(hit)
    }

    private var recommendationOptions: HomeRecommendationOptions { layout.recommendations(accountID: accountID) }

    private var homeReleaseOptions: HomeReleaseCalendarOptions { layout.releaseCalendar(accountID: accountID) }

    private var supportsCalendarSeeAllCard: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && catalog.server?.session.kind == .jellyfin
        #else
        false
        #endif
    }

    private var featureContext: MoonbaseFeatureContext? {
        accounts.featureMoonbaseContext(for: catalog.server?.session)
    }

    private var moonbaseOrderEndpoint: URL? {
        guard kidsModePolicy.allows(.requests), let context = featureContext,
              context.session == accounts.active else { return nil }
        return context.companion?.baseURL ?? context.session.baseURL
    }

    private var gamesContext: MoonbaseFeatureContext? {
        kidsModePolicy.enabled ? nil : featureContext
    }

    private var gameLibraryDiscovery: MoonbaseFeatureContext? {
        editingLayout || layout.hasEnabledGameShelves(accountID: accountID) ? gamesContext : nil
    }

    private var gameShelves: [HomeGameShelf] {
        guard let client = gamesClient(for: gamesContext) else { return [] }
        return HomeGameShelf.choices(in: gamesHome.libraries(for: client.identity))
    }

    private var gameLoad: GameLoad? {
        guard let gamesContext, let client = gamesClient(for: gamesContext) else { return nil }
        let selections = HomeGameShelf.enabled(in: gamesHome.libraries(for: client.identity), layout: layout, accountID: accountID)
        return selections.isEmpty ? nil : GameLoad(context: gamesContext, shelves: selections)
    }

    private func gamesClient(for context: MoonbaseFeatureContext?) -> MoonbaseGamesClient? {
        guard let context, let server = catalog.server, context.session == server.session else { return nil }
        return MoonbaseGamesClient(server: server, companion: context.companion)
    }

    private func gameItems(for row: String) -> [MoonbaseGame] {
        guard HomeGameShelf.containsRow(row), let client = gamesClient(for: gamesContext) else { return [] }
        return gamesHome.items(for: row, identity: client.identity)
    }

    private var discoverContext: MoonbaseFeatureContext? {
        kidsModePolicy.allows(.requests) ? featureContext : nil
    }

    private var calendarContext: MoonbaseFeatureContext? {
        kidsModePolicy.allows(.calendar) ? featureContext : nil
    }

    private var seasonalAvailability: ExternalChartsAvailability? {
        externalCharts.currentAvailability(for: discoverContext)
    }

    private var includesSeasonalOptions: Bool {
        SeasonalHomeQuery.isAvailable(context: discoverContext, active: accounts.active,
                                     availability: seasonalAvailability, allowsRows: kidsModePolicy.allows(.requests))
    }

    private var seasonalPreferences: SeasonalHomePreferences { layout.seasonalHomePreferences(accountID: accountID) }

    private var seasonalQuery: SeasonalHomeQuery? {
        SeasonalHomeQuery(context: discoverContext, active: accounts.active, availability: seasonalAvailability,
                          allowsRows: kidsModePolicy.allows(.requests), enabled: layout.isEnabled(row: HomeLayout.seasonal, accountID: accountID),
                          preferences: seasonalPreferences, deviceRegion: locale.region?.identifier, revision: catalog.homeRevision)
    }

    private var visibleSeasonalRow: SeasonalHomeRow? {
        guard let seasonalResult, seasonalResult.0 == seasonalQuery else { return nil }
        return seasonalResult.1.visible(hiding: seasonalPreferences.hiddenHolidays)
    }

    private var seasonalSeerrNavigation: SeerrTitleNavigation? {
        guard let context = discoverContext, context.session == accounts.active,
              context == seerrHome.context, context != seasonalSeerrDenial?.context else { return nil }
        return seerrHome.navigation
    }

    private func seasonalSuggestions(in row: SeasonalHomeRow, navigation: SeerrTitleNavigation?) -> [SeasonalHomeSuggestion] {
        guard let owner = discoverContext?.session else { return [] }
        let policy = SeerrDiscoveryPreferences(data: seerrDiscoveryData).contentPolicy(accountID: owner.accountID)
        return row.visibleSuggestions(owner: owner, authorized: navigation?.client.server.session, policy: policy)
    }

    @ViewBuilder
    private func seasonalShelf(_ row: SeasonalHomeRow, suggestions: [SeasonalHomeSuggestion], navigation: SeerrTitleNavigation?) -> some View {
        if let navigation, !suggestions.isEmpty {
            SeasonalHomeShelf(row: row, suggestions: suggestions, navigation: navigation, catalog: catalog,
                             accounts: accounts, denied: {
                guard let context = discoverContext, context.session == navigation.client.server.session,
                      context.companion == navigation.client.companion else { return }
                seasonalSeerrDenial = SeasonalSeerrDenial(context: context)
            }, open: open, rowStyle: rowStyle, imageType: rowImageType(HomeLayout.seasonal))
        } else {
            let shelf = CatalogModel.Shelf(title: row.title, items: row.items.map(catalog.resolved), stableID: HomeLayout.seasonal)
            MediaShelf(catalog: catalog, shelf: shelf, open: open, rowStyle: rowStyle, imageType: rowImageType(HomeLayout.seasonal))
        }
    }

    private var chartOptions: [ExternalChart] {
        externalCharts.charts(context: discoverContext, kidsMode: kidsModePolicy, custom: layout.externalRows(accountID: accountID))
    }

    private var externalRowsFeature: ExternalHomeRowsFeature? {
        guard let discoverContext, let status = externalCharts.currentAvailability(for: discoverContext) else { return nil }
        let kinds = ExternalHomeRow.Kind.allCases.filter { status.offers($0.source, kidsMode: kidsModePolicy) }
        #if os(iOS)
        let supportsBuiltinHomeOrder = UIDevice.current.userInterfaceIdiom == .phone && discoverContext.session.kind == .jellyfin
            && accounts.active == discoverContext.session && status.installed == true && status.syncEnabled == true
        #else
        let supportsBuiltinHomeOrder = false
        #endif
        return ExternalHomeRowsFeature(client: ExternalChartsClient(context: discoverContext), kinds: kinds,
                                       supportsSettingsSync: status.installed != false && status.syncEnabled != false,
                                       supportsBuiltinHomeOrder: supportsBuiltinHomeOrder,
                                       profileRevision: accounts.activeProfileRevision)
    }

    private var homeSettingsSyncContext: MoonbaseFeatureContext? {
        guard !kidsModePolicy.enabled, let context = featureContext, accounts.active == context.session,
              let status = externalCharts.currentAvailability(for: context),
              status.installed != false, status.syncEnabled != false else { return nil }
        return context
    }

    private var activityGroupingSyncContext: MoonbaseFeatureContext? {
        guard let context = homeSettingsSyncContext, MoonbaseActivityGrouping.supports(context.session.kind) else { return nil }
        return context
    }

    private var rowImageSyncLoad: RowImageSyncLoad? {
        guard scenePhase == .active, layout.syncsRowImages(accountID: accountID),
              let context = homeSettingsSyncContext else { return nil }
        return RowImageSyncLoad(context: context, changes: layout.pendingMoonbaseRowImages(accountID: accountID),
                                retry: rowImageSyncRetry)
    }

    private func syncRowImages(_ load: RowImageSyncLoad?) async {
        guard let load, let server = catalog.server, server.session == load.context.session else { return }
        let client = MoonbaseHomeSettingsClient(server: server, companion: load.context.companion)
        do {
            let remote = try await client.synchronizeRowImages(changes: load.changes) { rowImageSyncLoad == load }
            guard !Task.isCancelled, rowImageSyncLoad == load else { return }
            var current = HomeLayout(data: layoutData)
            current.applyMoonbaseRowImages(remote, confirmed: load.changes, accountID: load.context.session.accountID)
            if current.data != layoutData { layoutData = current.data }
        } catch {
            // Local choices and pending edits remain available during downtime.
        }
    }

    private var seasonalSyncLoad: SeasonalSyncLoad? {
        guard scenePhase == .active, layout.syncsSeasonalPreferences(accountID: accountID),
              let context = homeSettingsSyncContext else { return nil }
        return SeasonalSyncLoad(context: context, changes: layout.pendingSeasonalPreferences(accountID: accountID),
                                retry: seasonalSyncRetry)
    }

    private func syncSeasonalPreferences(_ load: SeasonalSyncLoad?) async {
        guard let load, let server = catalog.server, server.session == load.context.session else { return }
        let client = MoonbaseHomeSettingsClient(server: server, companion: load.context.companion)
        guard let remote = try? await client.synchronizeSeasonalPreferences(changes: load.changes, canPublish: { seasonalSyncLoad == load }),
              !Task.isCancelled, seasonalSyncLoad == load else { return }
        var current = HomeLayout(data: layoutData)
        current.applySyncedSeasonalPreferences(remote, confirming: load.changes, accountID: load.context.session.accountID)
        if current.data != layoutData { layoutData = current.data }
    }

    private var chartQuery: ExternalChartHome.Query? {
        guard let discoverContext else { return nil }
        let enabled = chartOptions.filter { layout.isEnabled(row: $0.homeRowID, accountID: accountID) }
        guard !enabled.isEmpty else { return nil }
        return ExternalChartHome.Query(context: discoverContext, charts: enabled, location: ExternalChartLocation(locale))
    }

    private func chart(for row: String) -> ExternalChart? {
        chartOptions.first { $0.homeRowID == row }
    }

    private var seerrHomeContext: MoonbaseFeatureContext? {
        guard let context = discoverContext, !SeerrAccountState.shared.isSignedOut(
            SeerrAccountScope(session: context.session, companion: context.companion)
        ) else { return nil }
        return context
    }

    private var currentSeerrShelves: [SeerrManagedShelf] {
        guard let seerrHomeContext, seerrHomeContext == seerrHome.context else { return [] }
        return seerrHome.shelves
    }

    private func seerrShelf(for row: String) -> SeerrManagedShelf? {
        guard let seerrHomeContext, seerrHomeContext == seerrHome.context else { return nil }
        return seerrHome.shelf(for: row)
    }

    private var calendarAvailability: ReleaseCalendarAvailability? {
        guard let calendarContext, let releaseAvailability, releaseAvailability.0 == calendarContext,
              releaseAvailability.1.isAvailable else { return nil }
        return releaseAvailability.1
    }

    private var releaseSections: [HomeReleaseSection] {
        HomeReleaseSection.allCases.filter { layout.isEnabled(row: $0.id, accountID: accountID) }
    }

    private var releaseLoad: ReleaseLoad? {
        guard let availability = calendarAvailability, !releaseSections.isEmpty, let context = calendarContext else { return nil }
        let sources = Set((homeReleaseOptions.merge ? HomeReleaseSection.allCases : releaseSections).map(\.source))
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let window = ReleaseCalendarWindow.countdown(containing: .now, calendar: gregorian,
                                                     configuration: .init(daysBack: 0, daysAhead: availability.countdown.daysAhead))
        let viewOptions: ReleaseCalendarViewPreferences
        if ReleaseCalendarViewPreferences.applies(to: context.session) {
            viewOptions = ReleaseCalendarPreferences(data: calendarPreferencesData)
                .options(accountID: context.session.accountID).viewPreferences ?? .init()
        } else {
            viewOptions = .init(spoilerSafe: hidesReleaseSpoilers, includeUnmonitored: includesUnmonitoredReleases)
        }
        return ReleaseLoad(context: context, window: window, sources: sources,
                           unmonitored: viewOptions.includeUnmonitored, hidesSpoilers: viewOptions.spoilerSafe)
    }

    private func calendarEntries(in section: HomeReleaseSection) -> [ReleaseCalendarEntry] {
        guard let result = releaseResult, result.0 == releaseLoad else { return [] }
        let options = homeReleaseOptions
        let window = result.0.window
        let sections = options.merge ? HomeReleaseSection.allCases : [section]
        return sections.flatMap {
            $0.select(from: result.1, options: options, day: window.interval.start, calendar: window.calendar)
        }.sorted { $0.precedes($1, calendar: window.calendar) }
    }

    private var allowsLibraryListDiscovery: Bool {
        #if os(tvOS)
        catalog.server?.session.kind == .jellyfin && !kidsModePolicy.enabled
        #else
        false
        #endif
    }

    private func libraryListDiscoveryLoad(_ kind: LibraryListKind) -> LibraryListDiscoveryLoad? {
        let enabled = switch kind {
        case .collection: layout.discoversCollectionRows(accountID: accountID)
        case .playlist: layout.discoversPlaylistRows(accountID: accountID)
        }
        guard allowsLibraryListDiscovery, enabled, let session = catalog.server?.session,
              accounts.active == session, catalog.homeRevision > 0 else { return nil }
        return .init(kind: kind, session: session, profileRevision: accounts.activeProfileRevision, revision: catalog.homeRevision)
    }

    private var linkedCollectionLoad: LinkedCollectionLoad? {
        guard let origin = libraryListDiscoveryLoad(.collection) else { return nil }
        let owners = federatedActivitySources.filter { $0 != origin.session && $0.kind == .jellyfin }
        guard !owners.isEmpty else { return nil }
        return .init(origin: origin, owners: owners)
    }

    private func linkedCollectionOwner(for row: HomeCustomRow) -> ServerSession? {
        guard let accountID = row.linkedCollectionAccountID else { return nil }
        return linkedCollectionLoad?.owners.first { $0.accountID == accountID }
    }

    private var linkedCollectionRows: [HomeCustomRow] {
        guard let load = linkedCollectionLoad, let linkedCollections,
              linkedCollections.origin.session == load.origin.session,
              linkedCollections.origin.profileRevision == load.origin.profileRevision else { return [] }
        return load.owners.flatMap { owner -> [HomeCustomRow] in
            guard let snapshot = linkedCollections.rows[owner.accountID], snapshot.owner == owner else { return [] }
            return snapshot.rows
        }
    }

    private func customRowTitle(_ row: HomeCustomRow) -> String {
        guard let owner = linkedCollectionOwner(for: row) else { return row.title }
        return "\(row.title) · \(owner.serverName)"
    }

    private var genreDiscoveryLoad: GenreDiscoveryLoad? {
        guard allowsLibraryListDiscovery, layout.discoversGenreRows(accountID: accountID),
              let session = catalog.server?.session, accounts.active == session, catalog.homeRevision > 0 else { return nil }
        return .init(session: session, profileRevision: accounts.activeProfileRevision, revision: catalog.homeRevision,
                     scope: layout.genreOptions(accountID: accountID).videoScope)
    }

    private var discoveredGenreRows: [HomeCustomRow] {
        guard let load = genreDiscoveryLoad, let discoveredGenres, discoveredGenres.load.session == load.session,
              discoveredGenres.load.profileRevision == load.profileRevision,
              discoveredGenres.load.scope == load.scope else { return [] }
        return discoveredGenres.rows
    }

    private var customRows: [HomeCustomRow] {
        guard !kidsModePolicy.enabled, catalog.server != nil else { return [] }
        let manual = layout.customRows(accountID: accountID)
        let manualLists = Set(manual.compactMap(\.libraryListSource))
        let kinds: [LibraryListKind] = [.collection, .playlist]
        let discovered = kinds.flatMap { kind -> [HomeCustomRow] in
            guard let load = libraryListDiscoveryLoad(kind), let result = discoveredLibraryLists[kind],
                  result.load.session == load.session, result.load.profileRevision == load.profileRevision else { return [] }
            return result.rows.filter { row in
                guard let source = row.libraryListSource else { return false }
                return !manualLists.contains(source)
            }
        }
        return manual + discovered + linkedCollectionRows + discoveredGenreRows
    }

    private var customLoad: CustomLoad {
        let rows = customRows.filter { layout.isEnabled(row: $0.id, accountID: accountID) }
        let linkedAccounts = Set(rows.compactMap(\.linkedCollectionAccountID))
        let linkedOwners = linkedCollectionLoad?.owners.filter { linkedAccounts.contains($0.accountID) } ?? []
        let hasDiscoveredCollections = rows.contains { HomeCustomRow.isDiscoveredCollection($0.id) }
        let hasDiscoveredPlaylists = rows.contains { $0.id.hasPrefix(HomeCustomRow.discoveredPlaylistPrefix) }
        let hasDiscoveredGenres = rows.contains { $0.id.hasPrefix(HomeCustomRow.discoveredGenrePrefix) }
        return CustomLoad(session: catalog.server?.session, rows: rows, linkedCollectionOwners: linkedOwners,
                          revision: catalog.homeRevision,
                          discoveredCollectionOptions: hasDiscoveredCollections ? layout.collectionRowOptions(accountID: accountID) : nil,
                          discoveredPlaylistOptions: hasDiscoveredPlaylists ? layout.playlistRowOptions(accountID: accountID) : nil,
                          discoveredGenreOptions: hasDiscoveredGenres ? layout.genreOptions(accountID: accountID) : nil,
                          discoveredProfileRevision: hasDiscoveredCollections || hasDiscoveredPlaylists || hasDiscoveredGenres
                              ? accounts.activeProfileRevision : nil,
                          showsDiscoveredCollectionEpisodes: hasDiscoveredCollections && layout.showsDiscoveredCollectionEpisodes(accountID: accountID),
                          showsDiscoveredPlaylistEpisodes: hasDiscoveredPlaylists && layout.showsDiscoveredPlaylistEpisodes(accountID: accountID))
    }

    private var recommendationLoad: RecommendationLoad {
        let options = recommendationOptions
        let supportsExtendedRecommendations: Bool
        #if os(iOS)
        supportsExtendedRecommendations = UIDevice.current.userInterfaceIdiom == .phone
        #elseif os(tvOS)
        supportsExtendedRecommendations = federatedActivitySources.isEmpty
        #else
        supportsExtendedRecommendations = false
        #endif
        let extendedViewerRevision: UUID?
        if supportsExtendedRecommendations,
           let owner = catalog.server?.session, owner.kind == .jellyfin, !owner.token.isEmpty,
           accounts.active == owner, !kidsModePolicy.enabled {
            extendedViewerRevision = accounts.activeProfileRevision
        } else {
            extendedViewerRevision = nil
        }
        return RecommendationLoad(options: options, revision: catalog.homeRevision,
                                  enabled: !kidsModePolicy.enabled && (catalog.isDemo || catalog.homeRevision > 0),
                                  extendedViewerRevision: extendedViewerRevision)
    }

    #if os(iOS) || os(tvOS)
    private func isExtendedRecommendationRow(_ row: String) -> Bool {
        guard let snapshot = recommendationSnapshot, snapshot.load.extendedViewerRevision != nil,
              snapshot.load == recommendationLoad else { return false }
        #if os(tvOS)
        guard layout.isEnabled(row: row, accountID: accountID) else { return false }
        #endif
        return snapshot.rows.contains { $0.id == row }
    }

    private func openRecommendation(_ item: MediaItem, in row: String) {
        let load = recommendationLoad
        guard atCatalogRoot, isExtendedRecommendationRow(row), load.options.scope.itemTypes().contains(item.type),
              visibleShelves[row]?.items.contains(where: { $0.id == item.id && $0.type == item.type }) == true else { return }
        recommendationReturn = .init(load: load, row: row, itemID: item.id)
        open(item)
    }

    private func restoreRecommendationRow() {
        guard var target = recommendationReturn, target.load == recommendationLoad,
              isExtendedRecommendationRow(target.row),
              visibleShelves[target.row]?.items.contains(where: { $0.id == target.itemID }) == true else {
            recommendationReturn = nil
            return
        }
        shelfHomePosition.scrollTo(id: target.row, anchor: .center)
        target.ready = true
        recommendationReturn = target
    }

    private func recommendationCardReturn(in row: String) -> Binding<String?>? {
        guard isExtendedRecommendationRow(row) else { return nil }
        return Binding {
            guard atCatalogRoot, let target = recommendationReturn, target.ready, target.row == row,
                  target.load == recommendationLoad else { return nil }
            return target.itemID
        } set: { value in
            if value == nil, recommendationReturn?.row == row { recommendationReturn = nil }
        }
    }
    #endif

    private var rewatchLoad: RewatchLoad {
        #if os(iOS)
        let supportsLibraryVisibility = UIDevice.current.userInterfaceIdiom == .phone
        #elseif os(tvOS)
        let supportsLibraryVisibility = true
        #else
        let supportsLibraryVisibility = false
        #endif
        let owner = catalog.server?.session
        let honorsLibraryVisibility = supportsLibraryVisibility && owner?.kind == .jellyfin && owner == accounts.active
        return RewatchLoad(options: layout.rewatch(accountID: accountID), revision: catalog.homeRevision,
                           enabled: !kidsModePolicy.enabled && catalog.homeRevision > 0 &&
                               layout.isEnabled(row: HomeLayout.rewatch, accountID: accountID),
                           honorsLibraryVisibility: honorsLibraryVisibility)
    }

    #if os(tvOS)
    private func openRewatchDetails(_ item: MediaItem) {
        guard item.type == "Movie" || item.type == "Episode" else {
            open(item)
            return
        }
        let load = rewatchLoad
        guard atCatalogRoot, load.enabled, load.honorsLibraryVisibility, rewatchLoadedFor == load,
              rewatchItems.contains(where: { $0.id == item.id && $0.type == item.type && $0.seriesID == item.seriesID })
        else { return }
        rewatchDetailsReturn = .init(load: load, profileRevision: accounts.activeProfileRevision, itemID: item.id)
        open(item)
    }

    private func currentRewatchDetailsReturn() -> RewatchDetailsReturn? {
        guard let target = rewatchDetailsReturn, target.load == rewatchLoad, target.load == rewatchLoadedFor,
              target.profileRevision == accounts.activeProfileRevision,
              rewatchItems.contains(where: { $0.id == target.itemID }) else { return nil }
        return target
    }

    private func restoreRewatchDetailsRow() {
        guard var target = currentRewatchDetailsReturn() else {
            rewatchDetailsReturn = nil
            return
        }
        shelfHomePosition.scrollTo(id: HomeLayout.rewatch, anchor: .center)
        target.ready = true
        rewatchDetailsReturn = target
    }

    private var rewatchCardReturn: Binding<String?> {
        Binding {
            guard atCatalogRoot, let target = currentRewatchDetailsReturn(), target.ready else { return nil }
            return target.itemID
        } set: { value in
            if value == nil { rewatchDetailsReturn = nil }
        }
    }
    #endif

    private var supportsShelfScrollReturn: Bool {
        #if os(tvOS)
        recommendationLoad.extendedViewerRevision != nil || rewatchDetailsReturn != nil
        #else
        recommendationLoad.extendedViewerRevision != nil
        #endif
    }

    private var availableRows: [HomeLayoutEditor.Row] {
        var builtins = [
            HomeLayoutEditor.Row(id: HomeLayout.featured, title: "Featured"),
            HomeLayoutEditor.Row(id: HomeLayout.pinnedLibraries, title: "Pinned Libraries"),
            HomeLayoutEditor.Row(id: HomeLayout.resume, title: "Continue Watching"),
            HomeLayoutEditor.Row(id: HomeLayout.nextUp, title: "Next Up")
        ]
        if let server = catalog.server, HomeListeningPage.supports(server.session.kind) {
            builtins.append(.init(id: HomeLayout.resumeAudio, title: String(localized: "Continue Listening")))
        }
        if liveTVScope != nil {
            builtins.append(.init(id: HomeLayout.liveTV, title: String(localized: "Live TV")))
        }
        builtins.append(.init(id: HomeLayout.latest, title: "Recently Added"))
        if catalog.server != nil {
            builtins.append(.init(id: HomeLayout.recentlyReleased, title: "Recently Released"))
        }
        builtins.append(.init(id: HomeLayout.rewatch, title: "Rewatch"))
        let libraries = if let latest = sharedLatestRows {
            latest.map { HomeLayoutEditor.Row(id: $0.id, title: $0.title) }
        } else {
            catalog.libraries.map { HomeLayoutEditor.Row(id: HomeLayout.latestInLibrary($0.id), title: "Latest in \($0.name)") }
        }
        let optional = if catalog.server != nil {
            availableSupplements.map { HomeLayoutEditor.Row(id: $0.id, title: $0.title) }
                + (allowsGenreShelf ? [.init(id: HomeLayout.genres, title: "Genres")] : [])
                + [HomeLayoutEditor.Row(id: HomeLayout.studios, title: "Studios")]
        } else {
            [HomeLayoutEditor.Row]()
        }
        let custom = customRows.map { HomeLayoutEditor.Row(id: $0.id, title: customRowTitle($0)) }
        let seerrRows = currentSeerrShelves.map { HomeLayoutEditor.Row(id: $0.homeRowID, title: $0.title) }
        let calendarRows = calendarAvailability != nil ? HomeReleaseSection.allCases.map {
            HomeLayoutEditor.Row(id: $0.id, title: $0.title)
        } : []
        let games = gameShelves.map { HomeLayoutEditor.Row(id: $0.id, title: $0.title) }
        let chartRows = chartOptions.map { HomeLayoutEditor.Row(id: $0.homeRowID, title: $0.title) }
        let seasonal = includesSeasonalOptions ? [HomeLayoutEditor.Row(id: HomeLayout.seasonal, title: "Seasonal Row")] : []
        let onNow = liveTVScope == nil ? [] : [HomeLayoutEditor.Row(id: HomeLayout.onNow, title: String(localized: "On Now"))]
        return builtins + libraries + optional + custom + seerrRows + calendarRows + games + chartRows + seasonal + onNow
    }

    private var availableSupplements: [HomeSupplement] {
        HomeSupplement.allCases.filter { !$0.isJellyfinTVOnly || allowsLibraryListDiscovery }
    }

    private var enabledSupplements: Set<HomeSupplement> {
        guard !kidsModePolicy.enabled else { return [] }
        let displaysFavoriteRows = !allowsLibraryListDiscovery || layout.displaysFavoriteRows(accountID: accountID)
        return Set(availableSupplements.filter {
            (!$0.isFavorite || displaysFavoriteRows) && layout.isEnabled(row: $0.id, accountID: accountID)
        })
    }

    private func linkedFavoriteScope(for section: HomeSupplement) -> LinkedFavorites.Scope? {
        guard allowsLibraryListDiscovery, LinkedFavorites.sections.contains(section),
              enabledSupplements.contains(section) else { return nil }
        let sources = federatedActivitySources.filter { $0.kind == .jellyfin && !$0.token.isEmpty }
        guard sources.count > 1, sources.first == catalog.server?.session else { return nil }
        return .init(section: section, sources: sources, profileRevision: accounts.activeProfileRevision,
                     options: layout.favoriteRowOptions(accountID: accountID))
    }

    private func linkedFavorites(for section: HomeSupplement) -> LinkedFavorites.Snapshot? {
        guard let result = linkedFavoriteResults[section], result.scope == linkedFavoriteScope(for: section) else { return nil }
        return result
    }

    private var supplementLoad: SupplementLoad? {
        guard let session = catalog.server?.session else { return nil }
        guard !allowsLibraryListDiscovery || accounts.active == session else { return nil }
        var sections = enabledSupplements
        if allowsLibraryListDiscovery { sections.subtract([.collections, .playlists]) }
        sections.subtract(LinkedFavorites.sections.filter { linkedFavoriteScope(for: $0) != nil })
        let options = allowsLibraryListDiscovery && sections.contains(where: \.isFavorite)
            ? layout.favoriteRowOptions(accountID: accountID) : nil
        let favoriteScopes: [HomeSupplement: HomeFavoriteShelfScope] = if let options {
            Dictionary(uniqueKeysWithValues: sections.filter(\.supportsFavoritePaging).map { section in
                (section, .init(session: session, profileRevision: accounts.activeProfileRevision, section: section, options: options))
            })
        } else {
            [:]
        }
        return .init(session: session, sections: sections, favoriteOptions: options, favoriteScopes: favoriteScopes)
    }

    private func libraryListShelfLoad(_ kind: LibraryListKind) -> LibraryListShelfLoad? {
        let section: HomeSupplement = kind == .playlist ? .playlists : .collections
        guard allowsLibraryListDiscovery, enabledSupplements.contains(section),
              let session = catalog.server?.session, accounts.active == session, catalog.homeRevision > 0 else { return nil }
        let options = kind == .playlist ? layout.playlistRowOptions(accountID: accountID) : layout.collectionRowOptions(accountID: accountID)
        return .init(kind: kind, session: session, profileRevision: accounts.activeProfileRevision, revision: catalog.homeRevision,
                     options: options)
    }

    private func libraryListShelfItems(_ kind: LibraryListKind) -> [MediaItem] {
        guard let load = libraryListShelfLoad(kind), let sorted = sortedLibraryListShelves[kind],
              load.session == sorted.load.session, load.profileRevision == sorted.load.profileRevision else { return [] }
        return sorted.items
    }

    private var imageTypeRows: [HomeLayoutEditor.Row] {
        guard rowStyle == .classic else { return [] }
        let catalogRowIDs: Set<String> = [HomeLayout.resume, HomeLayout.nextUp, HomeLayout.latest,
                                          HomeLayout.recentlyReleased, HomeLayout.rewatch, HomeLayout.seasonal,
                                          HomeLayout.onNow, HomeLayout.liveTV]
        let shelves = visibleShelves
        let musicLibraries = Set(catalog.libraries.filter { ["music", "audiobooks"].contains($0.collectionType ?? "") }
            .map { HomeLayout.latestInLibrary($0.id) })
        return availableRows.filter { row in
            if let shelf = shelves[row.id] {
                return shelf.items.contains { !["Audio", "AudioBook", "MusicAlbum", "MusicArtist"].contains($0.type) }
            }
            if HomeLayout.isLatestInLibrary(row.id) { return !musicLibraries.contains(row.id) }
            return catalogRowIDs.contains(row.id)
        }
    }

    private func rowImageType(_ row: String) -> NativeHomeRowImageType? {
        layout.imageType(row: row, accountID: accountID)
    }

    private var visibleShelves: [String: CatalogModel.Shelf] {
        let hasSharedLatest = sharedLatestRows != nil
        var shelves: [String: CatalogModel.Shelf] = [:]
        for shelf in catalog.shelves {
            if hasSharedLatest && (shelf.id == HomeLayout.latest || HomeLayout.isLatestInLibrary(shelf.id)) { continue }
            let visible: [MediaItem]
            if shelf.id == HomeLayout.resume {
                visible = visibility.continueWatching(shelf.items, accountID: accountID)
            } else if shelf.id == HomeLayout.nextUp, let jellyfinNextUpVisibility {
                visible = shelf.items.filter { jellyfinNextUpVisibility.showsInNextUp($0, accountID: accountID) }
            } else {
                visible = shelf.items
            }
            let titles = kidsModePolicy.visibleItems(visible)
            if !titles.isEmpty {
                shelves[shelf.id] = CatalogModel.Shelf(title: shelf.title, items: titles, wide: shelf.wide, stableID: shelf.id)
            }
        }
        for row: ActivityRow in [.standaloneResume, .standaloneNextUp] {
            guard let paging = currentActivityPaging(for: row) else { continue }
            let items = visibleActivityItems(paging)
            let id = row.shelfID
            if items.isEmpty && !canPageFilteredActivity(paging, visible: items) {
                shelves[id] = nil
            } else {
                let title = row == .standaloneResume ? String(localized: "Continue Watching") : String(localized: "Next Up")
                shelves[id] = CatalogModel.Shelf(title: title, items: items, wide: true, stableID: id)
            }
        }
        if let listening = listeningSnapshot {
            let items = listening.items.map(catalog.resolved).filter(HomeListeningPage.isResumableAudio)
            let visible = visibility.continueWatching(items, accountID: accountID)
            if !visible.isEmpty || listening.nextOffset != nil {
                shelves[HomeLayout.resumeAudio] = CatalogModel.Shelf(
                    title: String(localized: "Continue Listening"), items: visible, stableID: HomeLayout.resumeAudio
                )
            }
        }
        for section in enabledSupplements {
            if linkedFavoriteScope(for: section) != nil { continue }
            let loaded = switch section {
            case .collections where allowsLibraryListDiscovery: libraryListShelfItems(.collection)
            case .playlists where allowsLibraryListDiscovery: libraryListShelfItems(.playlist)
            case let favorite where allowsLibraryListDiscovery && favorite.supportsFavoritePaging:
                favoriteShelf(for: favorite)?.items ?? []
            default: supplements[section] ?? []
            }
            let items = loaded.map(catalog.resolved).filter { item in
                !section.isFavorite || item.userData?.isFavorite != false
            }
            if !items.isEmpty {
                shelves[section.id] = CatalogModel.Shelf(title: section.title, items: items, stableID: section.id)
            }
        }
        if !kidsModePolicy.enabled, let snapshot = recommendationSnapshot,
           snapshot.load.extendedViewerRevision == nil || snapshot.load == recommendationLoad {
            for recommendation in snapshot.rows where recommendationOptions.rowIDs.contains(recommendation.id) {
                let items = recommendation.items.map(catalog.resolved).filter { item in
                    recommendationOptions.includeWatched || item.userData?.played != true
                }
                if !items.isEmpty {
                    shelves[recommendation.id] = CatalogModel.Shelf(
                        title: "Since you watched \(recommendation.anchor.name)", items: items, stableID: recommendation.id
                    )
                }
            }
        }
        if rewatchLoad.enabled, !rewatchItems.isEmpty {
            shelves[HomeLayout.rewatch] = CatalogModel.Shelf(title: "Rewatch", items: rewatchItems, stableID: HomeLayout.rewatch)
        }
        let custom = customLoad
        for row in custom.rows where custom.session == customItemsOwner {
            let rowItems: [MediaItem]
            if let scope = custom.genreScope(for: row) {
                guard let paging = genreShelfPaging[row.id], paging.scope == scope else { continue }
                rowItems = paging.items
            } else {
                guard let cached = customItems[row.id], cached.owner == custom.owner(for: row),
                      cached.source == row.source else { continue }
                rowItems = cached.items
            }
            guard !rowItems.isEmpty else { continue }
            let items = row.linkedCollectionAccountID == nil ? rowItems.map(catalog.resolved) : rowItems
            shelves[row.id] = CatalogModel.Shelf(title: customRowTitle(row), items: items, stableID: row.id)
        }
        if mergesActivity {
            let combined = combinedLocalItems
            let canPage = currentActivityPaging(for: .combined).map { canPageFilteredActivity($0, visible: combined) } ?? false
            if combined.isEmpty && !canPage {
                shelves[HomeLayout.resume] = nil
            } else {
                shelves[HomeLayout.resume] = CatalogModel.Shelf(
                    title: String(localized: CombinedHomeActivity.title), items: combined, wide: true, stableID: HomeLayout.resume
                )
            }
        }
        if kidsModePolicy.enabled {
            let continuing = kidsModePolicy.continuing(resume: shelves[HomeLayout.resume]?.items ?? [],
                                                       nextUp: shelves.removeValue(forKey: HomeLayout.nextUp)?.items ?? [])
            if !continuing.isEmpty {
                shelves[HomeLayout.resume] = CatalogModel.Shelf(title: "Continue Watching", items: continuing, wide: true,
                                                               stableID: HomeLayout.resume)
            }
            let libraries = kidsModePolicy.visibleItems(catalog.libraries)
            if !libraries.isEmpty {
                shelves[KidsModePolicy.myMediaRow] = CatalogModel.Shelf(title: "My Media", items: libraries + [LibrariesView.favorites],
                                                                       stableID: KidsModePolicy.myMediaRow)
            }
        }
        return shelves
    }

    private func visibleRows(shelves: [String: CatalogModel.Shelf], additionalRows: Set<String>) -> [String] {
        let ids = availableRows.map(\.id) + catalog.shelves.map(\.id) + recommendationOptions.rowIDs
        let preferred = layout.enabledRows(defaults: ids, accountID: accountID, mergingActivity: mergesActivity,
                                           moonbaseOrderEndpoint: moonbaseOrderEndpoint)
        return kidsModePolicy.homeRows(preferred, libraries: catalog.libraries).filter { id in
            switch id {
            case HomeLayout.featured: !featuredTitles.isEmpty && mediaBarHeight != nil
            case HomeLayout.pinnedLibraries: !pinnedLibraries.isEmpty
            default:
                if let section = HomeReleaseSection(rawValue: id) {
                    (!homeReleaseOptions.merge || section == releaseSections.first) && !calendarEntries(in: section).isEmpty
                } else if let chart = chart(for: id) {
                    !externalCharts.items(in: chart, matching: chartQuery).isEmpty
                } else {
                    additionalRows.contains(id) || shelves[id] != nil || seerrShelf(for: id) != nil || !gameItems(for: id).isEmpty
                }
            }
        }
    }

    var body: some View {
        let shelves = visibleShelves
        let activity = federatedActivityShelves
        let listening = sharedListeningHits
        let listeningRows = listening.isEmpty ? [] : [HomeLayout.resumeAudio]
        let latest = Dictionary(uniqueKeysWithValues: (sharedLatestRows ?? []).map { ($0.id, $0) })
        let genres = genreSnapshot
        let genreRows = genres.map { !$0.cards.isEmpty || $0.canLoadMore } == true ? [HomeLayout.genres] : []
        let releases = currentRecentShelves(for: .released) ?? []
        let releaseRows = releases.isEmpty ? [] : [HomeLayout.recentlyReleased]
        let seasonal = visibleSeasonalRow
        let seasonalNavigation = seasonalSeerrNavigation
        let suggested = seasonal.map { seasonalSuggestions(in: $0, navigation: seasonalNavigation) } ?? []
        let seasonalRows = seasonal.map { !$0.items.isEmpty || !suggested.isEmpty } == true ? [HomeLayout.seasonal] : []
        let studios = studioCards
        let studioRows = studios.isEmpty ? [] : [HomeLayout.studios]
        let liveTV = liveTVSnapshot
        let now = Date.now
        let onNow = liveTV?.cards.filter { $0.program.isAiring(at: now) } ?? []
        let liveTVRows = liveTVOptions.showsHub && liveTV?.channels.isEmpty == false ? [HomeLayout.liveTV] : []
        let onNowRows = liveTVOptions.showsStandalone && !onNow.isEmpty ? [HomeLayout.onNow] : []
        let sharedFavorites = Dictionary(uniqueKeysWithValues: LinkedFavorites.sections.compactMap { section in
            linkedFavorites(for: section).map { (section.id, $0) }
        })
        let linkedFavoriteRows = sharedFavorites.compactMap { row, snapshot in
            !snapshot.hits.isEmpty || snapshot.canLoadMore ? row : nil
        }
        let additionalRows = Set(activity.keys).union(listeningRows).union(latest.keys)
            .union(genreRows).union(releaseRows).union(seasonalRows).union(studioRows).union(liveTVRows).union(onNowRows)
            .union(linkedFavoriteRows)
        let rows = visibleRows(shelves: shelves, additionalRows: additionalRows)
        let content = Group {
            if catalog.loadingHome && catalog.shelves.isEmpty {
                ProgressView("Loading Home")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = catalog.homeError, rows.isEmpty {
                ContentUnavailableView {
                    Label("Home Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await catalog.loadHome(force: true) } }
                    #if os(tvOS)
                    if gamesContext != nil { homeOptions }
                    #endif
                }
            } else if rows.isEmpty && (kidsModePolicy.enabled ||
                       catalog.shelves.isEmpty && catalog.featured == nil && pinnedLibraries.isEmpty) {
                VStack {
                    ContentUnavailableView("Your Library Is Empty", systemImage: "film", description: Text("Add media to your server to see it here."))
                    #if os(tvOS)
                    if gamesContext != nil { homeOptions }
                    #endif
                }
            } else if rows.isEmpty {
                #if os(tvOS)
                VStack {
                    ContentUnavailableView("No Titles on Home", systemImage: "eye.slash")
                    homeOptions
                }
                #else
                ContentUnavailableView("No Titles on Home", systemImage: "eye.slash",
                                       description: Text("Choose the rows to show in Home Options."))
                #endif
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(rows, id: \.self) { row in
                            if row == HomeLayout.featured, let mediaBarHeight {
                                featuredBar(height: mediaBarHeight)
                            } else if row == HomeLayout.pinnedLibraries {
                                pinnedShelf
                            } else if row == HomeLayout.liveTV, let scope = liveTVScope, let liveTV {
                                liveTVSection(liveTV, onNow: onNow, scope: scope)
                            } else if row == HomeLayout.onNow, let scope = liveTVScope {
                                onNowShelf(onNow, scope: scope, row: HomeLayout.onNow, heading: "home.onNow.standalone")
                            } else if row == HomeLayout.resumeAudio, !listening.isEmpty {
                                FederatedHomeActivityShelf(title: "Continue Listening", identifier: "home.federated-listening",
                                    hits: listening, catalog: catalog, open: openSharedListeningHit, rowStyle: rowStyle,
                                    imageType: rowImageType(row), isListeningShelf: true, hideListeningHit: hideSharedListeningHit)
                            } else if let hits = activity[row] {
                                let isResume = row == HomeLayout.resume
                                FederatedHomeActivityShelf(
                                    title: mergesActivity ? "Continue Watching & Next Up" : isResume ? "Continue Watching" : "Next Up",
                                    identifier: isResume ? "home.federated-resume" : "home.federated-next-up",
                                    hits: hits, catalog: catalog, open: playsActivityOnSelect ? playFederatedActivityItem : openFederatedHomeHit,
                                    openDetails: playsActivityOnSelect ? openFederatedActivityDetails : nil,
                                    playFromMenu: offersFederatedActivityPlaybackMenu ? playFederatedActivityFromMenu : nil,
                                    hide: isResume ? hideVideoActivity : nil, canHideFromContinueWatching: canHideFromContinueWatching,
                                    hideFromNextUp: allowsJellyfinNextUpDismissal ? hideNextUpActivity : nil,
                                    rowStyle: rowStyle, imageType: rowImageType(row), returnFocus: federatedActivityReturnFocus
                                )
                            } else if let snapshot = sharedFavorites[row] {
                                linkedFavoriteShelf(snapshot)
                            } else if let shelf = latest[row] {
                                recentShelf(shelf, section: .added)
                            } else if row == HomeLayout.recentlyReleased {
                                ForEach(releases) { recentShelf($0, section: .released) }
                            } else if row == HomeLayout.genres, let genres {
                                HomeGenresShelf(snapshot: genres, accounts: accounts, shared: !federatedActivitySources.isEmpty,
                                                loading: genrePage != nil, loadMore: loadMoreGenres)
                            } else if row == HomeLayout.studios {
                                HomeStudioShelfView(cards: studios, shared: !federatedActivitySources.isEmpty,
                                                    open: openHomeStudio, returnFocus: studioReturnFocus)
                            } else if row == HomeLayout.seasonal, let seasonal {
                                seasonalShelf(seasonal, suggestions: suggested, navigation: seasonalNavigation)
                            } else if let shelf = shelves[row] {
                                catalogShelf(shelf, row: row)
                            } else if let managed = seerrShelf(for: row), let navigation = seerrHome.navigation {
                                SeerrManagedHomeShelf(shelf: managed, navigation: navigation)
                            } else if let chart = chart(for: row), let query = chartQuery {
                                ExternalChartShelf(chart: chart, entries: externalCharts.items(in: chart, matching: query),
                                                   client: ExternalChartsClient(context: query.context, libraryIndex: catalog.externalChartLibraryIndex))
                            } else if let shelf = gameShelves.first(where: { $0.id == row }), let client = gamesClient(for: gamesContext) {
                                HomeGameShelfView(shelf: shelf, games: gameItems(for: row), client: client)
                            } else if let section = HomeReleaseSection(rawValue: row), let server = catalog.server,
                                      let availability = calendarAvailability {
                                HomeReleaseCalendarShelf(section: section, entries: calendarEntries(in: section),
                                    options: homeReleaseOptions,
                                    client: ReleaseCalendarClient(server: server, companion: calendarContext?.companion),
                                    availability: availability, libraries: catalog.libraries,
                                    progress: releaseResult?.2 ?? [:], usesSeeAllCard: supportsCalendarSeeAllCard)
                            }
                        }
                        #if os(tvOS)
                        if !kidsModePolicy.enabled {
                            if catalog.server?.session.kind == .jellyfin {
                                HStack {
                                    homeOptions
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, CatalogLayout.inset)
                                .focusSection()
                            } else {
                                homeOptions.padding(.horizontal, CatalogLayout.inset)
                            }
                        }
                        #endif
                    }
                    .padding(.vertical, 8)
                    #if os(iOS)
                    .environment(\.homeCardPresentation, cardPresentation)
                    .scrollTargetLayout()
                    #elseif os(tvOS)
                    .scrollTargetLayout(isEnabled: supportsShelfScrollReturn)
                    #endif
                }
                #if os(iOS) || os(tvOS)
                .scrollPosition(supportsShelfScrollReturn ? $shelfHomePosition : .constant(ScrollPosition()))
                #endif
                #if os(iOS)
                .refreshable { await refreshHome() }
                #endif
            }
        }
        .modifier(NativeThemeCanvas())
        .modifier(FederatedTitleGate(accounts: accounts, tab: .home, selection: $foreignActivitySelection))
        .navigationTitle("Home")
        .toolbar {
            if let server = catalog.server, let availability = calendarAvailability,
               ReleaseCalendarPreferences(data: calendarPreferencesData).options(accountID: accountID)
                    .allowsNavigation(available: availability.isAvailable, allowed: kidsModePolicy.allows(.calendar)) {
                ToolbarItem {
                    NavigationLink {
                        ReleaseCalendarView(client: ReleaseCalendarClient(server: server, companion: calendarContext?.companion),
                                            libraries: catalog.libraries, availability: availability)
                    } label: {
                        Label("Release Calendar", systemImage: "calendar")
                    }
                    .accessibilityIdentifier("home.release-calendar")
                }
            }
            #if os(iOS)
            if !kidsModePolicy.enabled {
                ToolbarItem { homeOptions }
            }
            #endif
        }
        .sheet(isPresented: $editingLayout) {
            HomeLayoutEditor(accountID: accountID, rows: availableRows, customCatalog: catalog,
                             includesReleaseOptions: calendarAvailability != nil, includesCalendarSeeAllCard: supportsCalendarSeeAllCard,
                             externalRowsFeature: externalRowsFeature,
                             moonbaseOrderEndpoint: moonbaseOrderEndpoint, includesLatestOptions: catalog.server != nil, includesSeasonalOptions: includesSeasonalOptions,
                             includesActivityMerge: true, includesActivityAction: allowsActivityAction,
                             includesLibraryListDiscovery: allowsLibraryListDiscovery,
                             imageTypeRows: imageTypeRows, allowsRowImageSync: homeSettingsSyncContext != nil,
                             retryRowImageSync: { rowImageSyncRetry += 1 },
                             allowsSeasonalSync: homeSettingsSyncContext != nil, retrySeasonalSync: { seasonalSyncRetry += 1 },
                             activityGroupingSyncContext: activityGroupingSyncContext, homeSettingsAccounts: accounts,
                             onLatestSettingsSaved: {
                                 cancelLatestPages()
                                 recentShelves.removeAll()
                                 await catalog.loadHome(force: true)
                             })
        }
        .navigationDestination(item: $featuredOutsideTitle) { slide in
            if case .chart(let title, _, _, let showsUserRatings) = slide, let context = discoverContext {
                ExternalChartDetails(title: title,
                                     client: ExternalChartsClient(context: context, libraryIndex: catalog.externalChartLibraryIndex),
                                     showsUserRatings: showsUserRatings)
            }
        }
        .navigationDestination(item: $onNowSelection) { selection in
            HomeOnNowProgramDetails(selection: selection, authorized: {
                selection.scope == liveTVScope && liveTVOptions.isEnabled
            }, tune: tuneLiveTV)
        }
        .navigationDestination(item: $customGenre) { row in
            if !kidsModePolicy.enabled {
                if case .genre(let libraryID, let genreID, let scope) = row.source,
                   let library = catalog.libraries.first(where: { $0.id == libraryID }) {
                    LibraryItemsView(catalog: catalog, library: library, open: open,
                                     genre: GenreCategory(id: genreID, name: row.title, count: nil), genreScope: scope)
                } else if case .discoveredGenre(let genreID, let scope) = row.source,
                          discoveredGenreRows.contains(where: { $0.id == row.id && $0.source == row.source }) {
                    LibraryItemsView(catalog: catalog, library: nil, open: open,
                                     genre: GenreCategory(id: genreID, name: row.title, count: nil), genreScope: scope)
                }
            }
        }
        .modifier(HomeOnNowUnavailableAlert(shown: $liveTVWatchUnavailable))
        #if os(tvOS)
        .alert("Could Not Update Favorites", isPresented: favoriteChangeAlert) {
            Button("OK", role: .cancel) {}
        }
        .alert("Series not found", isPresented: unavailableEpisodeSeriesAlert) {
            Button("OK", role: .cancel) {}
        }
        .alert("Could Not Update Watched Status", isPresented: episodeWatchAlert) {
            Button("OK", role: .cancel) {}
        }
        .onChange(of: supplementLoad?.favoriteScopes) { _, scopes in
            if case .shelf(let scope)? = failedFavoriteChange?.scope, scopes?[scope.section] != scope {
                failedFavoriteChange = nil
            }
            if case .shelf(let scope)? = localScopedCardFocus?.scope, scopes?[scope.section] != scope {
                localScopedCardFocus = nil
            }
        }
        .onChange(of: layout.latestOptions(accountID: accountID)) { _, _ in
            if case .latest(_)? = failedFavoriteChange?.scope { failedFavoriteChange = nil }
            if case .latest(_)? = localScopedCardFocus?.scope { localScopedCardFocus = nil }
        }
        #endif
        .onChange(of: liveTVScope) { _, _ in
            liveTVWatch = nil
            liveTVWatchUnavailable = false
        }
        .onChange(of: kidsModePolicy.enabled) { _, enabled in
            if enabled {
                customGenre = nil
                latestLibraryFocusReturn = nil
            }
        }

        return observeActivityPaging(content)
        .onChange(of: catalog.loadingHome) { _, loading in
            if loading {
                cancelActivityPaging()
                for rowID in Array(genreShelfPageTasks.keys) { cancelGenreShelfPage(rowID) }
                for section in Array(favoriteShelfPageTasks.keys) { cancelFavoriteShelfPage(section) }
                cancelLinkedFavoritePages()
            }
        }
        .onChange(of: localNextUpWindow) { _, window in
            Task { await catalog.updateHomeNextUpWindow(window) }
        }
        .onChange(of: atCatalogRoot) { _, atRoot in
            if atRoot {
                studioFocusReturn?.ready = true
                latestLibraryFocusReturn?.ready = true
                #if os(iOS) || os(tvOS)
                if recommendationReturn != nil { restoreRecommendationRow() }
                #endif
                #if os(tvOS)
                if rewatchDetailsReturn != nil { restoreRewatchDetailsRow() }
                localHomeCardReturn?.ready = true
                if let target = homeCardPlaybackReturn {
                    homeCardPlaybackReturn = nil
                    if isCurrentLocalHomeCardScope(target.scope) { localScopedCardFocus = target }
                }
                #endif
            } else {
                cancelActivityPaging()
            }
        }
        .task(id: observedActivityPagingRequest) { await loadActivityPage(observedActivityPagingRequest) }
        .task { await catalog.loadHome() }
        #if os(iOS) || os(tvOS)
        .task(id: homeAvailabilityScope) {
            if let scope = homeAvailabilityScope { await watchHomeAvailability(scope) }
        }
        #endif
        .task(id: featuredSourceLoad) { await loadFeaturedSource(featuredSourceLoad) }
        .task(id: featuredReleaseLoad) { await loadFeaturedReleases(featuredReleaseLoad) }
        .task(id: featuredRatingsLoad) { await loadFeaturedRatings(featuredRatingsLoad) }
        .task(id: federatedActivityLoad(for: HomeLayout.resume)) {
            await loadFederatedActivity(federatedActivityLoad(for: HomeLayout.resume), row: HomeLayout.resume)
        }
        .task(id: federatedActivityLoad(for: HomeLayout.nextUp)) {
            await loadFederatedActivity(federatedActivityLoad(for: HomeLayout.nextUp), row: HomeLayout.nextUp)
        }
        .task(id: recentLoad(for: .added)) { await loadRecentShelves(.added) }
        .task(id: recentLoad(for: .released)) { await loadRecentShelves(.released) }
        .task(id: genreLoad) { await loadGenres(genreLoad) }
        .task(id: listeningLoad) { await loadListening(listeningLoad) }
        .task(id: liveTVLoad) { await refreshLiveTVHome(liveTVLoad) }
        .task(id: liveTVWatch) { await watchLiveTV(liveTVWatch) }
        .task(id: studioLoad) { await loadStudios(studioLoad) }
        .onDisappear {
            for rowID in Array(genreShelfPageTasks.keys) { cancelGenreShelfPage(rowID) }
            for section in Array(favoriteShelfPageTasks.keys) { cancelFavoriteShelfPage(section) }
            cancelLinkedFavoritePages()
            cancelActivityPaging()
            cancelLatestPages()
            genrePage?.cancel()
            genrePage = nil
            listeningPageTask?.cancel()
            listeningPageTask = nil
        }
        .task(id: calendarContext) { await checkCalendarAvailability(calendarContext) }
        .task(id: releaseLoad) { await loadCalendarReleases(request: releaseLoad) }
        .task(id: seerrHomeContext) { await loadSeerrHome(seerrHomeContext) }
        .task(id: discoverContext) { await externalCharts.discover(context: discoverContext) }
        .task(id: chartQuery) { await externalCharts.load(chartQuery) }
        .task(id: rowImageSyncLoad) { await syncRowImages(rowImageSyncLoad) }
        .task(id: seasonalSyncLoad) { await syncSeasonalPreferences(seasonalSyncLoad) }
        .task(id: seasonalQuery) { await loadSeasonalHome(seasonalQuery) }
        .task(id: gameLibraryDiscovery) {
            if let client = gamesClient(for: gameLibraryDiscovery) { await gamesHome.discover(client: client) }
        }
        .task(id: gameLoad) {
            if let load = gameLoad, let client = gamesClient(for: load.context) { await gamesHome.load(load.shelves, client: client) }
        }
        .task(id: supplementLoad) { await loadSupplements(supplementLoad) }
        .task(id: linkedFavoriteScope(for: .favoriteMovies)) {
            await loadLinkedFavorites(for: .favoriteMovies, scope: linkedFavoriteScope(for: .favoriteMovies))
        }
        .task(id: linkedFavoriteScope(for: .favoriteShows)) {
            await loadLinkedFavorites(for: .favoriteShows, scope: linkedFavoriteScope(for: .favoriteShows))
        }
        .task(id: linkedFavoriteScope(for: .favoriteEpisodes)) {
            await loadLinkedFavorites(for: .favoriteEpisodes, scope: linkedFavoriteScope(for: .favoriteEpisodes))
        }
        .task(id: libraryListShelfLoad(.collection)) { await loadSortedLibraryListShelf(libraryListShelfLoad(.collection)) }
        .task(id: libraryListShelfLoad(.playlist)) { await loadSortedLibraryListShelf(libraryListShelfLoad(.playlist)) }
        .task(id: libraryListDiscoveryLoad(.collection)) { await discoverLibraryLists(libraryListDiscoveryLoad(.collection)) }
        .task(id: libraryListDiscoveryLoad(.playlist)) { await discoverLibraryLists(libraryListDiscoveryLoad(.playlist)) }
        .task(id: linkedCollectionLoad) { await discoverLinkedCollections(linkedCollectionLoad) }
        .task(id: genreDiscoveryLoad) { await discoverGenres(genreDiscoveryLoad) }
        .task(id: customLoad) { await loadCustomRows(customLoad) }
        .task(id: rewatchLoad) {
            let load = rewatchLoad
            #if os(tvOS)
            if !load.honorsLibraryVisibility || rewatchLoadedFor != load {
                rewatchItems = []
                rewatchDetailsReturn = nil
            }
            #else
            rewatchItems = []
            #endif
            guard load.enabled, let server = catalog.server else { return }
            let items = await RewatchClient(server: server).items(load.options,
                                                                  honorsLibraryVisibility: load.honorsLibraryVisibility)
            guard !Task.isCancelled, load == rewatchLoad else { return }
            rewatchItems = items
            #if os(tvOS)
            rewatchLoadedFor = load
            if currentRewatchDetailsReturn() == nil { rewatchDetailsReturn = nil }
            #endif
        }
        .task(id: recommendationLoad) {
            let load = recommendationLoad
            if load.extendedViewerRevision != nil, recommendationSnapshot?.load == load { return }
            recommendationReturn = nil
            recommendationSnapshot = nil
            guard load.enabled, !load.options.rowIDs.isEmpty else { return }
            let extendsRail = load.extendedViewerRevision != nil
            #if os(iOS) || os(tvOS)
            let honorsLibraryVisibility = extendsRail
            #else
            let honorsLibraryVisibility = false
            #endif
            let rows = await catalog.recommendationShelves(load.options, extendsRail: extendsRail,
                                                           honorsLibraryVisibility: honorsLibraryVisibility)
            if !Task.isCancelled, load == recommendationLoad { recommendationSnapshot = (load, rows) }
        }
    }

    private func loadSeerrHome(_ context: MoonbaseFeatureContext?) async {
        let server = catalog.server
        let allowed = context != nil && context?.session == server?.session
        let existingDenial = seasonalSeerrDenial
        await seerrHome.load(server: server, companion: context?.companion, allowed: allowed)
        if !Task.isCancelled, context == seerrHomeContext, context == seerrHome.context, seerrHome.navigation != nil,
           seasonalSeerrDenial == existingDenial {
            seasonalSeerrDenial = nil
        }
    }

    private func checkCalendarAvailability(_ context: MoonbaseFeatureContext?) async {
        guard let context, let server = catalog.server, server.session == context.session else { return }
        let client = ReleaseCalendarClient(server: server, companion: context.companion)
        if let availability = try? await client.availability(), !Task.isCancelled, context == calendarContext {
            releaseAvailability = (context, availability)
        }
    }

    private func loadCalendarReleases(request: ReleaseLoad?) async {
        guard let request, let server = catalog.server, request.context.session == server.session else { return }
        let client = ReleaseCalendarClient(server: server, companion: request.context.companion)
        guard let entries = try? await client.load(window: request.window, includeUnmonitored: request.unmonitored,
                                                   sources: request.sources) else { return }
        let progress = request.hidesSpoilers ? await client.seriesProgress(for: entries) : [:]
        guard !Task.isCancelled, request == releaseLoad else { return }
        releaseResult = (request, entries, progress)
    }

    private func customRowAction(_ row: HomeCustomRow) -> () -> Void {
        {
            switch row.source {
            case .playlist(let id), .discoveredPlaylist(let id):
                open(MediaItem(id: id, name: row.title, type: LibraryListKind.playlist.itemType))
            case .collection(let id), .discoveredCollection(let id):
                open(MediaItem(id: id, name: row.title, type: LibraryListKind.collection.itemType))
            case .linkedDiscoveredCollection(_, let id):
                openLinkedCollectionItem(MediaItem(id: id, name: row.title, type: LibraryListKind.collection.itemType), row: row)
            case .genre, .discoveredGenre: customGenre = row
            }
        }
    }

    private func loadSeasonalHome(_ query: SeasonalHomeQuery?) async {
        guard !Task.isCancelled, query == seasonalQuery else { return }
        guard let query, let server = catalog.server else { seasonalResult = nil; return }
        let client = SeasonalHomeClient(server: server, companion: query.context.companion)
        let row = try? await client.load(country: query.country, allYear: query.allYear)
        guard !Task.isCancelled, query == seasonalQuery else { return }
        seasonalResult = row.map { (query, $0) }
    }

    private func loadGenres(_ request: GenreLoad?) async {
        genrePage?.cancel()
        genrePage = nil
        guard let request else { genreResult = nil; return }
        let snapshot = try? await FederatedHomeGenres().snapshot(sources: request.sources, options: request.options)
        guard !Task.isCancelled, request == genreLoad, let snapshot else { return }
        genreResult = (request, snapshot)
    }

    private func liveTVSection(_ snapshot: HomeLiveTV.Snapshot, onNow: [HomeOnNow.Card],
                               scope: HomeLiveTV.Scope) -> some View {
        let client = LiveTVClient(session: scope.session)
        let sort = LiveTVChannelSortPreferences(data: channelSortData).order(for: scope.session.accountID)
        let favorites = snapshot.favorites(order: sort)
        return VStack(alignment: .leading, spacing: 24) {
            HomeLiveTVHub(client: client, authorized: {
                scope == liveTVScope && liveTVOptions.showsHub
            }) { item, isLive, resumeTicks in
                playLiveTV(item, scope.session, isLive, resumeTicks)
            }
            if liveTVOptions.showsBundledOnNow, !onNow.isEmpty {
                onNowShelf(onNow, scope: scope, row: HomeLayout.liveTV, heading: "home.liveTV.onNow")
            }
            if !favorites.isEmpty {
                HomeFavoriteChannelsShelf(channels: favorites, client: client, watching: liveTVWatch != nil) { channel in
                    guard scope == liveTVScope, liveTVWatch == nil, liveTVOptions.showsHub else { return }
                    liveTVWatch = .favorite(scope, channelID: channel.id)
                }
            }
        }
    }

    private func onNowShelf(_ cards: [HomeOnNow.Card], scope: HomeLiveTV.Scope, row: String, heading: String) -> some View {
        func imageType() -> NativeHomeRowImageType? {
            rowStyle == .classic ? rowImageType(row) : nil
        }
        return HomeOnNowShelf(cards: cards, client: .init(session: scope.session), headingIdentifier: heading,
                              style: rowStyle, imageType: imageType(), watching: liveTVWatch != nil) { artwork, expanded in
            let showsShelf = row == HomeLayout.onNow ? liveTVOptions.showsStandalone : liveTVOptions.showsBundledOnNow
            let desired = expanded && rowStyle == .modern ? NativeHomeRowImageType.thumb : imageType()
            return showsShelf && liveTVLoad?.scope == scope && artwork.time.contains(.now)
                && liveTVSnapshot?.cards.first { $0.id == artwork.programID }?.artwork(for: desired) == artwork
        } watch: { card in
            guard scope == liveTVScope, liveTVWatch == nil, liveTVOptions.isEnabled else { return }
            liveTVWatch = .airing(.init(scope: scope, card: card))
        } showDetails: { card in
            if scope == liveTVScope { onNowSelection = .init(scope: scope, card: card) }
        }
        .id(scope)
    }

    private func tuneLiveTV(_ channel: LiveTVItem, origin: ServerSession) {
        playLiveTV(channel, origin, true, 0)
    }

    private func watchLiveTV(_ watch: HomeLiveTV.Watch?) async {
        guard let watch else { return }
        defer { if liveTVWatch == watch { liveTVWatch = nil } }
        func authorized() -> Bool {
            watch.scope == liveTVScope && watch.isEnabled(in: liveTVOptions) && atCatalogRoot && scenePhase == .active
        }
        do {
            switch watch {
            case .airing(let selection):
                try await HomeOnNow.watch(selection, authorized: authorized, tune: tuneLiveTV)
            case .favorite(let scope, let channelID):
                let client = LiveTVClient(session: scope.session)
                let channel = try await HomeLiveTV.validatedFavorite(channelID, authorized: authorized, channels: client.channels)
                try Task.checkCancellation()
                guard authorized() else { return }
                tuneLiveTV(channel, origin: scope.session)
            }
        } catch where Task.isCancelled {
            return
        } catch {
            guard authorized() else { return }
            liveTVWatchUnavailable = true
            liveTVRefresh += 1
        }
    }

    private func refreshLiveTVHome(_ request: LiveTVHomeLoad?) async {
        guard let request else {
            if liveTVScope == nil || !liveTVOptions.isEnabled { liveTVResult = nil }
            return
        }
        let client = LiveTVClient(session: request.scope.session)
        while !Task.isCancelled, request == liveTVLoad {
            let snapshot = await HomeLiveTV.snapshot(options: request.options, authorized: { request == liveTVLoad },
                                                     channels: client.channels, programs: { try await client.onNowPrograms() })
            guard !Task.isCancelled, request == liveTVLoad, let snapshot else { return }
            liveTVResult = (request, snapshot)
            let interval = min(60, snapshot.cards.compactMap { $0.program.end?.timeIntervalSinceNow }.min() ?? 60)
            do { try await Task.sleep(for: .seconds(max(1, interval))) }
            catch { return }
        }
    }

    private func loadStudios(_ request: StudioLoad?) async {
        guard !Task.isCancelled, request == studioLoad else { return }
        if let target = studioFocusReturn, request?.matchesShelf(target.load) != true { studioFocusReturn = nil }
        guard let request else { studioResult = nil; return }
        let cards = try? await HomeStudioShelf().cards(sources: request.sources, options: request.options)
        guard !Task.isCancelled, request == studioLoad else { return }
        studioResult = cards.map { (request, $0) }
    }

    private func loadMoreGenres() {
        guard genrePage == nil, let request = genreLoad, let snapshot = genreSnapshot else { return }
        genrePage = Task {
            defer { if !Task.isCancelled { genrePage = nil } }
            let next = try? await FederatedHomeGenres().extend(snapshot, authorized: request.sources)
            guard !Task.isCancelled, request == genreLoad, let next else { return }
            genreResult = (request, next)
        }
    }

    private func loadListening(_ request: ListeningLoad?) async {
        guard !Task.isCancelled, request == listeningLoad else { return }
        listeningPageTask?.cancel()
        listeningPageTask = nil
        listeningPageFailed = false
        guard let request else {
            listeningResult = nil
            sharedListeningResult = nil
            return
        }
        if !request.sharedSources.isEmpty {
            let snapshot = try? await FederatedHomeActivity.continueListening.snapshot(sources: request.sharedSources)
            guard !Task.isCancelled, request == listeningLoad else { return }
            sharedListeningResult = snapshot.map { (request, $0) }
            return
        }
        guard let first = try? await HomeListeningPage.load(from: MediaServer(session: request.session), offset: 0),
              !Task.isCancelled, request == listeningLoad else { return }
        var snapshot = HomeListeningPage()
        snapshot.append(first)
        listeningResult = (request, snapshot)
    }

    private func loadMoreListening() {
        guard listeningPageTask == nil, let request = listeningLoad,
              var snapshot = listeningSnapshot, let offset = snapshot.nextOffset else { return }
        listeningPageFailed = false
        listeningPageTask = Task {
            defer { if !Task.isCancelled { listeningPageTask = nil } }
            let page = try? await HomeListeningPage.load(from: MediaServer(session: request.session), offset: offset)
            guard !Task.isCancelled, request == listeningLoad else { return }
            guard let page else {
                listeningPageFailed = true
                return
            }
            snapshot.append(page)
            listeningResult = (request, snapshot)
        }
    }

    private func openSharedListeningHit(_ hit: FederatedSearch.Hit) {
        guard sharedListeningHits.contains(hit) else { return }
        if hit.session == listeningLoad?.session {
            openActivityDetails(hit.item)
        } else {
            foreignActivitySelection = accounts.federatedListeningSelection(hit)
        }
    }

    private func hideSharedListeningHit(_ hit: FederatedSearch.Hit) {
        guard sharedListeningHits.contains(hit) else { return }
        var updated = visibility
        updated.hide(hit.item, accountID: hit.session.accountID)
        saveVisibility(updated)
    }

    private func openListeningItem(_ item: MediaItem) {
        guard let snapshot = listeningSnapshot, snapshot.items.contains(where: { $0.id == item.id }),
              HomeListeningPage.isResumableAudio(item) else { return }
        open(item)
    }

    private enum SupplementContent: Sendable {
        case preview([MediaItem])
        case firstPage(HomeFavoriteShelfScope, MediaPage)
    }

    private func loadLinkedFavorites(for section: HomeSupplement, scope: LinkedFavorites.Scope?) async {
        guard !Task.isCancelled, scope == linkedFavoriteScope(for: section) else { return }
        cancelLinkedFavoritePage(section)
        guard let scope else {
            linkedFavoriteResults[section] = nil
            linkedFavoriteFocus[section] = nil
            return
        }
        if linkedFavoriteResults[section]?.scope == scope { return }
        linkedFavoriteResults[section] = nil
        let snapshot = try? await LinkedFavorites().firstPage(scope)
        guard !Task.isCancelled, scope == linkedFavoriteScope(for: section) else { return }
        linkedFavoriteResults[section] = snapshot
    }

    private func loadMoreLinkedFavorites(for section: HomeSupplement, focusedID: FederatedSearch.Hit.ID? = nil) {
        guard scenePhase == .active, atCatalogRoot, !editingLayout, !catalog.loadingHome,
              linkedFavoritePages[section] == nil, let snapshot = linkedFavorites(for: section), snapshot.canLoadMore,
              focusedID.map(snapshot.shouldLoad(near:)) ?? true else { return }
        linkedFavoritePages[section] = Task {
            let next = try? await LinkedFavorites().nextPage(snapshot)
            guard !Task.isCancelled, snapshot.scope == linkedFavoriteScope(for: section) else { return }
            if let next { linkedFavoriteResults[section] = next }
            linkedFavoritePages[section] = nil
        }
    }

    private func cancelLinkedFavoritePage(_ section: HomeSupplement) {
        linkedFavoritePages[section]?.cancel()
        linkedFavoritePages[section] = nil
    }

    private func cancelLinkedFavoritePages() {
        for section in Array(linkedFavoritePages.keys) { cancelLinkedFavoritePage(section) }
    }

    private func linkedFavoriteShelf(_ snapshot: LinkedFavorites.Snapshot) -> some View {
        let section = snapshot.scope.section
        let row = section.id
        let hits: [FederatedSearch.Hit] = snapshot.hits.compactMap { hit in
            let item = hit.session == catalog.server?.session ? catalog.resolved(hit.item) : hit.item
            return item.userData?.isFavorite == false ? nil : FederatedSearch.Hit(session: hit.session, item: item)
        }
        let returnFocus = Binding {
            atCatalogRoot && foreignActivitySelection == nil ? linkedFavoriteFocus[section] : nil
        } set: { linkedFavoriteFocus[section] = $0 }
        return VStack(alignment: .leading, spacing: 12) {
            Text(section.title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("catalog.shelf.heading.\(row)")
                .padding(.horizontal, CatalogLayout.inset)
            NativeHomeMediaRow(items: hits, style: rowStyle, prefersWide: false, identifier: row,
                               media: \.item, imageType: rowImageType(row), returnFocus: returnFocus,
                               onItemFocused: { loadMoreLinkedFavorites(for: section, focusedID: $0) }) { hit, wide, artwork in
                let owner = hit.session == catalog.server?.session ? catalog : CatalogModel(session: hit.session)
                VStack(alignment: .leading, spacing: 5) {
                    MediaTile(catalog: owner, item: hit.item, wide: wide, homeImageType: artwork) { _ in
                        guard linkedFavoriteScope(for: section) == snapshot.scope else { return }
                        linkedFavoriteFocus[section] = hit.id
                        openFederatedHomeHit(hit)
                    }
                    .accessibilityHint(hit.session.serverName)
                    Text(hit.session.serverName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
            }
            if linkedFavoritePages[section] != nil {
                ProgressView().padding(.horizontal, CatalogLayout.inset)
            } else if snapshot.hasFailure || (hits.isEmpty && snapshot.canLoadMore) {
                let title: LocalizedStringKey = snapshot.hasFailure ? "Try Again" : "Load More"
                Button(title) { loadMoreLinkedFavorites(for: section) }
                    .accessibilityIdentifier("home.favorites.retryPage")
                    .padding(.horizontal, CatalogLayout.inset)
            }
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private func loadSupplements(_ load: SupplementLoad?) async {
        guard !Task.isCancelled, load == supplementLoad else { return }
        for section in Array(favoriteShelfPaging.keys) where favoriteShelfPaging[section]?.scope != load?.favoriteScopes[section] {
            cancelFavoriteShelfPage(section)
            favoriteShelfPaging[section] = nil
        }
        guard let load, let server = catalog.server else { return }
        await withTaskGroup(of: (HomeSupplement, SupplementContent?).self) { group in
            for section in load.sections {
                if let scope = load.favoriteScopes[section] {
                    guard favoriteShelfPaging[section]?.scope != scope else { continue }
                    group.addTask {
                        let page = try? await section.favoritePage(server: server, options: scope.options, offset: 0)
                        return (section, page.map { .firstPage(scope, $0) })
                    }
                } else {
                    group.addTask {
                        let items = try? await section.load(server: server, favoriteOptions: load.favoriteOptions)
                        return (section, items.map { .preview($0) })
                    }
                }
            }
            var previews: [HomeSupplement: [MediaItem]] = [:]
            for await (section, content) in group {
                guard !Task.isCancelled, load == supplementLoad else { return }
                switch content {
                case .preview(let items):
                    previews[section] = items
                case .firstPage(let scope, let page):
                    favoriteShelfPaging[section] = .init(scope: scope, firstPage: page, pageSize: HomeSupplement.favoritePageSize)
                case nil:
                    break
                }
            }
            if !Task.isCancelled, load == supplementLoad { supplements = previews }
        }
    }

    private func favoriteShelf(for section: HomeSupplement) -> HomeFavoriteShelfPaging? {
        guard let scope = supplementLoad?.favoriteScopes[section],
              let paging = favoriteShelfPaging[section], paging.scope == scope else { return nil }
        return paging
    }

    private func loadMoreFavoriteShelf(_ section: HomeSupplement, focusedID: String? = nil) {
        #if os(tvOS)
        if case .shelf(let pending)? = pendingFavoriteChange, favoriteShelf(for: section)?.scope == pending { return }
        #endif
        guard scenePhase == .active, atCatalogRoot, !editingLayout, !catalog.loadingHome,
              let paging = favoriteShelf(for: section), let server = catalog.server,
              focusedID.map(paging.shouldLoad(near:)) ?? paging.hasFailure,
              let request = favoriteShelfPaging[section]?.start() else { return }
        let homeRevision = catalog.homeRevision
        favoriteShelfPageTasks[section] = Task {
            guard !Task.isCancelled, favoriteShelf(for: section)?.request == request else { return }
            let page = try? await section.favoritePage(server: server, options: request.scope.options, offset: request.offset)
            guard !Task.isCancelled, favoriteShelfPaging[section]?.request == request else { return }
            favoriteShelfPageTasks[section] = nil
            guard !catalog.loadingHome, catalog.homeRevision == homeRevision,
                  let scope = favoriteShelf(for: section)?.scope else {
                favoriteShelfPaging[section]?.cancel()
                return
            }
            favoriteShelfPaging[section]?.finish(request, page: page, currentScope: scope)
        }
    }

    private func cancelFavoriteShelfPage(_ section: HomeSupplement) {
        favoriteShelfPageTasks.removeValue(forKey: section)?.cancel()
        favoriteShelfPaging[section]?.cancel()
    }

    #if os(tvOS)
    private func isCurrentLocalFavoriteShelf(_ scope: HomeFavoriteShelfScope) -> Bool {
        guard scope.section == .favoriteMovies || scope.section == .favoriteShows ||
              scope.section == .favoriteEpisodes else { return false }
        return scope.session.kind == .jellyfin &&
            accounts.active == scope.session && catalog.server?.session == scope.session &&
            accounts.activeProfileRevision == scope.profileRevision && favoriteShelf(for: scope.section)?.scope == scope
    }

    private func latestMovieScope(for row: String) -> LatestMovieScope? {
        guard localLatestLibrary(for: row)?.collectionType?.lowercased() == "movies",
              let session = catalog.server?.session else { return nil }
        return .init(row: row, session: session, profileRevision: accounts.activeProfileRevision)
    }

    private func isCurrentLocalHomeCardScope(_ scope: LocalHomeCardScope, item: MediaItem? = nil) -> Bool {
        switch scope {
        case .shelf(let shelf):
            guard isCurrentLocalFavoriteShelf(shelf) else { return false }
            guard let item else { return true }
            return item.type == shelf.section.mediaType &&
                favoriteShelf(for: shelf.section)?.items.contains(where: { $0.id == item.id }) == true
        case .latest(let latest):
            guard latestMovieScope(for: latest.row) == latest else { return false }
            guard let item else { return true }
            return item.type == "Movie" && visibleShelves[latest.row]?.items.contains {
                $0.id == item.id && $0.type == "Movie"
            } == true
        }
    }

    private func playLocalHomeItem(_ item: MediaItem, scope: LocalHomeCardScope) {
        guard atCatalogRoot, let catalogPlayFromHome, let session = catalog.server?.session,
              let playable = NativeMediaBarActivation.homePlayableItem(catalog.resolved(item), policy: kidsModePolicy) else { return }
        func authorizes() -> Bool {
            federatedActivitySources.isEmpty && isCurrentLocalHomeCardScope(scope, item: playable)
        }
        guard authorizes() else { return }
        let intent = NativeMediaBarActivation.Intent(item: playable, accountID: session.accountID,
                                                     source: .homeCard, authorizes: authorizes)
        homeCardPlaybackReturn = .init(scope: scope, id: playable.id)
        catalogPlayFromHome(intent)
    }

    private func changeLocalFavorite(_ item: MediaItem, scope: LocalHomeCardScope, enabled: Bool) {
        guard atCatalogRoot, pendingFavoriteChange == nil, isCurrentLocalHomeCardScope(scope, item: item),
              catalog.resolved(item).userData?.isFavorite == !enabled else { return }
        pendingFavoriteChange = scope
        if case .shelf(let shelf) = scope { cancelFavoriteShelfPage(shelf.section) }
        Task {
            defer { pendingFavoriteChange = nil }
            do {
                try await catalog.updateJellyfinFavorite(itemID: item.id, type: item.type, enabled: enabled) {
                    isCurrentLocalHomeCardScope(scope, item: item)
                }
                guard isCurrentLocalHomeCardScope(scope, item: item) else { return }
                let target: String? = if case .shelf(let shelf) = scope {
                    favoriteShelfPaging[shelf.section]?.removeLoadedItem(item.id)
                } else {
                    item.id
                }
                if atCatalogRoot, let target {
                    localScopedCardFocus = LocalScopedCard(scope: scope, id: target)
                }
            } catch {
                guard atCatalogRoot, isCurrentLocalHomeCardScope(scope, item: item) else { return }
                failedFavoriteChange = LocalScopedCard(scope: scope, id: item.id)
            }
        }
    }

    private var favoriteChangeAlert: Binding<Bool> {
        Binding {
            guard atCatalogRoot, let failedFavoriteChange else { return false }
            return isCurrentLocalHomeCardScope(failedFavoriteChange.scope)
        } set: { shown in
            guard !shown, let failedFavoriteChange else { return }
            if atCatalogRoot, isCurrentLocalHomeCardScope(failedFavoriteChange.scope) {
                localScopedCardFocus = failedFavoriteChange
            }
            self.failedFavoriteChange = nil
        }
    }

    private func localScopedCardReturnFocus(_ scope: LocalHomeCardScope) -> Binding<String?> {
        Binding {
            guard atCatalogRoot, localScopedCardFocus?.scope == scope, isCurrentLocalHomeCardScope(scope) else { return nil }
            return localScopedCardFocus?.id
        } set: { id in
            if id == nil, localScopedCardFocus?.scope == scope { localScopedCardFocus = nil }
        }
    }
    #endif

    private func loadSortedLibraryListShelf(_ load: LibraryListShelfLoad?) async {
        guard let load, let server = catalog.server, server.session == load.session else { return }
        guard let items = try? await LibraryListsClient(server: server).sortedJellyfinHomeLists(load.kind, options: load.options),
              !Task.isCancelled, load == libraryListShelfLoad(load.kind) else { return }
        sortedLibraryListShelves[load.kind] = (load, items)
    }

    private func discoverLibraryLists(_ load: LibraryListDiscoveryLoad?) async {
        guard let load, let server = catalog.server, server.session == load.session else { return }
        guard let rows = try? await LibraryListsClient(server: server).discoveredJellyfinHomeLists(load.kind),
              !Task.isCancelled, load == libraryListDiscoveryLoad(load.kind) else { return }
        discoveredLibraryLists[load.kind] = (load, rows)
    }

    private func discoverLinkedCollections(_ load: LinkedCollectionLoad?) async {
        guard !Task.isCancelled, load == linkedCollectionLoad else { return }
        guard let load else { linkedCollections = nil; return }
        let previous = linkedCollections
        let retainsOrigin = previous?.origin.session == load.origin.session &&
            previous?.origin.profileRevision == load.origin.profileRevision
        let rows = retainsOrigin ? previous?.rows.filter { load.owners.contains($0.value.owner) } ?? [:] : [:]
        linkedCollections = (load.origin, rows)
        await withTaskGroup(of: (ServerSession, [HomeCustomRow]?).self) { group in
            for owner in load.owners {
                group.addTask {
                    let rows = try? await LibraryListsClient(server: MediaServer(session: owner))
                        .discoveredJellyfinHomeLists(.collection)
                    return (owner, rows?.compactMap { row in
                        guard case .discoveredCollection(let id) = row.source else { return nil }
                        return HomeCustomRow(source: .linkedDiscoveredCollection(accountID: owner.accountID, id: id),
                                             title: row.title)
                    })
                }
            }
            for await (owner, rows) in group {
                guard !Task.isCancelled, load == linkedCollectionLoad else { return }
                if let rows { linkedCollections?.rows[owner.accountID] = (owner, rows) }
            }
        }
    }

    private func discoverGenres(_ load: GenreDiscoveryLoad?) async {
        guard !Task.isCancelled, load == genreDiscoveryLoad else { return }
        guard let load else { discoveredGenres = nil; return }
        guard let server = catalog.server, server.session == load.session,
              let genres = try? await GenreBrowser(server: server).discoveredJellyfinHomeGenres(scope: load.scope),
              !Task.isCancelled, load == genreDiscoveryLoad else { return }
        discoveredGenres = (load, genres.map {
            HomeCustomRow(source: .discoveredGenre(id: $0.id, scope: load.scope), title: $0.name)
        })
    }

    private func loadCustomRows(_ load: CustomLoad) async {
        guard !Task.isCancelled, load == customLoad else { return }
        let genreScopes = Dictionary(uniqueKeysWithValues: load.rows.compactMap { row in
            load.genreScope(for: row).map { (row.id, $0) }
        })
        for rowID in Array(genreShelfPaging.keys) where genreShelfPaging[rowID]?.scope != genreScopes[rowID] {
            cancelGenreShelfPage(rowID)
            genreShelfPaging[rowID] = nil
        }
        guard let server = catalog.server else { return }
        if customItemsOwner != server.session {
            customItemsOwner = server.session
            customItems = [:]
            completedCustomLoad = nil
        }
        let ids = Set(load.rows.map(\.id))
        customItems = customItems.filter { ids.contains($0.key) }
        guard load.revision > 0 else { return }
        var rows = load.rows
        if let previous = completedCustomLoad, previous.session == load.session, previous.revision == load.revision,
           previous.rows == load.rows, previous.discoveredProfileRevision == load.discoveredProfileRevision,
           previous.linkedCollectionOwners == load.linkedCollectionOwners {
            let collectionsChanged = previous.discoveredCollectionOptions != load.discoveredCollectionOptions
                || previous.showsDiscoveredCollectionEpisodes != load.showsDiscoveredCollectionEpisodes
            let playlistsChanged = previous.discoveredPlaylistOptions != load.discoveredPlaylistOptions
                || previous.showsDiscoveredPlaylistEpisodes != load.showsDiscoveredPlaylistEpisodes
            let genresChanged = previous.discoveredGenreOptions != load.discoveredGenreOptions
            if collectionsChanged || playlistsChanged || genresChanged {
                rows = load.rows.filter { row in
                    (collectionsChanged && HomeCustomRow.isDiscoveredCollection(row.id))
                        || (playlistsChanged && row.id.hasPrefix(HomeCustomRow.discoveredPlaylistPrefix))
                        || (genresChanged && row.id.hasPrefix(HomeCustomRow.discoveredGenrePrefix))
                }
            }
        }
        rows.removeAll { row in
            guard let genreScope = genreScopes[row.id] else { return false }
            // A playback progress refresh does not change this shelf's viewer, filter or order.
            return genreShelfPaging[row.id]?.scope == genreScope
        }
        await withTaskGroup(of: (HomeCustomRow, ServerSession, CustomRowContent?).self) { group in
            var pending = rows.makeIterator()
            func enqueue() {
                guard let row = pending.next(), let owner = load.owner(for: row) else { return }
                let rowServer = owner == server.session ? server : MediaServer(session: owner)
                group.addTask {
                    if let scope = genreScopes[row.id] {
                        let page = await Self.genreShelfPage(scope, title: row.title, offset: 0)
                        return (row, owner, page.map { .genre(scope, $0) })
                    }
                    let items = try? await row.items(on: rowServer,
                                                     discoveredCollectionOptions: load.discoveredCollectionOptions ?? .init(),
                                                     discoveredPlaylistOptions: load.discoveredPlaylistOptions ?? .init(),
                                                     showsDiscoveredCollectionEpisodes: load.showsDiscoveredCollectionEpisodes,
                                                     showsDiscoveredPlaylistEpisodes: load.showsDiscoveredPlaylistEpisodes)
                    let preservesOccurrences = row.id.hasPrefix(HomeCustomRow.discoveredPlaylistPrefix)
                    return (row, owner, items.map { .items(HomeCustomRow.preview($0, preservesOccurrences: preservesOccurrences)) })
                }
            }
            for _ in 0..<4 { enqueue() }
            for await (row, owner, content) in group {
                guard !Task.isCancelled, load == customLoad else { return }
                switch content {
                case .items(let items): customItems[row.id] = (owner, row.source, items)
                case .genre(let scope, let page):
                    genreShelfPaging[row.id] = .init(scope: scope, firstPage: page, pageSize: FederatedHomeGenres.pageSize)
                case nil: break
                }
                enqueue()
            }
        }
        if !Task.isCancelled, load == customLoad { completedCustomLoad = load }
    }

    private enum CustomRowContent: Sendable {
        case items([MediaItem])
        case genre(HomeGenreShelfPaging.Scope, MediaPage)
    }

    private nonisolated static func genreShelfPage(_ scope: HomeGenreShelfPaging.Scope, title: String, offset: Int) async -> MediaPage? {
        let genre = GenreCategory(id: scope.genreID, name: title, count: nil)
        let browser = GenreBrowser(server: MediaServer(session: scope.session))
        return try? await browser.discoveredJellyfinHomeGenreMembers(
            genre, scope: scope.options.videoScope, options: scope.options, offset: offset
        )
    }

    private func currentGenreShelfScope(_ rowID: String) -> HomeGenreShelfPaging.Scope? {
        guard rowID.hasPrefix(HomeCustomRow.discoveredGenrePrefix) else { return nil }
        let load = customLoad
        guard let row = load.rows.first(where: { $0.id == rowID }) else { return nil }
        return load.genreScope(for: row)
    }

    private func loadMoreGenreShelf(_ rowID: String, title: String, focusedID: String? = nil) {
        guard scenePhase == .active, atCatalogRoot, !editingLayout, !catalog.loadingHome,
              let scope = currentGenreShelfScope(rowID), let paging = genreShelfPaging[rowID], paging.scope == scope,
              focusedID.map(paging.shouldLoad(near:)) ?? paging.hasFailure,
              let request = genreShelfPaging[rowID]?.start() else { return }
        let homeRevision = catalog.homeRevision
        genreShelfPageTasks[rowID] = Task {
            guard !Task.isCancelled, currentGenreShelfScope(rowID) == scope else { return }
            let page = await Self.genreShelfPage(scope, title: title, offset: request.offset)
            guard !Task.isCancelled, genreShelfPaging[rowID]?.request == request else { return }
            genreShelfPageTasks[rowID] = nil
            guard !catalog.loadingHome, catalog.homeRevision == homeRevision,
                  currentGenreShelfScope(rowID) == scope else {
                genreShelfPaging[rowID]?.cancel()
                return
            }
            genreShelfPaging[rowID]?.finish(request, page: page, currentScope: scope)
        }
    }

    private func cancelGenreShelfPage(_ rowID: String) {
        genreShelfPageTasks.removeValue(forKey: rowID)?.cancel()
        genreShelfPaging[rowID]?.cancel()
    }

    #if os(iOS) || os(tvOS)
    private func watchHomeAvailability(_ scope: HomeAvailabilityRecovery.Scope) async {
        guard scope == homeAvailabilityScope, let server = catalog.server else { return }
        let observation = catalog.homeAvailability.begin(scope)

        func isCurrent() -> Bool {
            !Task.isCancelled && scope == homeAvailabilityScope && catalog.homeAvailability.isCurrent(observation)
        }

        while isCurrent() {
            let verdict = await HomeAvailabilityRecovery.probe(server)
            guard isCurrent() else { return }
            if catalog.homeAvailability.receive(verdict, from: observation, resumeRevision: catalog.homeResumeRevision,
                                               isRefreshing: catalog.loadingHome || refreshingHome) {
                let revision = catalog.homeRevision
                await catalog.loadHome(force: true, whileCurrent: isCurrent)
                catalog.homeAvailability.complete(observation, committed: catalog.homeRevision != revision)
            }
            guard isCurrent() else { return }
            do { try await Task.sleep(for: catalog.homeAvailability.interval) }
            catch { return }
        }
    }
    #endif

    private func refreshHome() async {
        let owner = catalog.server?.session
        guard !refreshingHome, owner == nil || owner == accounts.active else { return }
        #if os(tvOS)
        guard offersJellyfinHomeRefresh, !catalog.loadingHome else { return }
        let revision = accounts.activeProfileRevision
        func isCurrent() -> Bool {
            !Task.isCancelled && owner == catalog.server?.session && owner == accounts.active
                && revision == accounts.activeProfileRevision
        }
        #endif
        refreshingHome = true
        defer { refreshingHome = false }

        #if os(tvOS)
        await catalog.loadHome(force: true, whileCurrent: isCurrent)
        guard isCurrent() else { return }
        #else
        await catalog.loadHome(force: true)
        guard !Task.isCancelled, owner == nil || owner == accounts.active else { return }
        #endif
        await loadSupplements(supplementLoad)
        #if os(iOS)
        await loadSeerrHome(seerrHomeContext)
        await externalCharts.discover(context: discoverContext)
        await externalCharts.load(chartQuery, refresh: true)
        await checkCalendarAvailability(calendarContext)
        await loadCalendarReleases(request: releaseLoad)
        if let client = gamesClient(for: gameLibraryDiscovery) {
            await gamesHome.discover(client: client, force: true)
            if let load = gameLoad, load.context == gamesContext { await gamesHome.load(load.shelves, client: client, force: true) }
        }
        #endif
    }

    private var offersJellyfinHomeRefresh: Bool {
        guard let owner = catalog.server?.session, owner.kind == .jellyfin, owner == accounts.active else { return false }
        #if os(tvOS)
        return atCatalogRoot && !kidsModePolicy.enabled
        #else
        return true
        #endif
    }

    @ViewBuilder private var homeRefreshAction: some View {
        if offersJellyfinHomeRefresh {
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task { await refreshHome() }
            }
            .disabled(refreshingHome || catalog.loadingHome)
            .accessibilityIdentifier("home.refresh")
        }
    }

    private var homeOptions: some View {
        Menu("Home Options", systemImage: "ellipsis.circle") {
            #if os(iOS)
            homeRefreshAction
            #endif
            Button("Edit Home", systemImage: "rectangle.grid.1x2") { editingLayout = true }
            if visibility.hasHidden(accountID: accountID) {
                Button("Restore Hidden Titles", systemImage: "eye") {
                    var updated = visibility
                    updated.restore(accountID: accountID)
                    saveVisibility(updated)
                }
            }
            #if os(tvOS)
            homeRefreshAction
            #endif
        }
        .accessibilityIdentifier("home.options")
    }

    private var pinnedShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pinned Libraries")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                HStack {
                    ForEach(pinnedLibraries) { library in
                        Button(library.name, systemImage: library.artworkSymbol) { open(library) }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("home.pinned.\(library.id)")
                    }
                }
            }
        }
        .padding(.horizontal, CatalogLayout.inset)
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private func hide(_ item: MediaItem) {
        var updated = visibility
        updated.hide(item, accountID: accountID)
        saveVisibility(updated)
    }

    private func hideVideoActivity(_ item: MediaItem) {
        #if os(tvOS)
        if let viewer = catalog.server?.session, viewer.kind == .jellyfin {
            guard viewer == accounts.active, !kidsModePolicy.enabled, canHideFromContinueWatching(item),
                  visibility.showsInContinueWatching(item, accountID: viewer.accountID) else { return }
            hide(item)
            resetJellyfinBookmark(for: item, viewer: viewer)
            return
        }
        #endif
        hide(item)
    }

    private func hideNextUpActivity(_ item: MediaItem) {
        #if os(tvOS)
        guard allowsJellyfinNextUpDismissal, let viewer = catalog.server?.session,
              HomeVisibility.canHideFromNextUp(item), visibility.showsInNextUp(item, accountID: viewer.accountID) else { return }
        var updated = visibility
        updated.hideFromNextUp(item, accountID: viewer.accountID)
        saveVisibility(updated)
        resetJellyfinBookmark(for: item, viewer: viewer)
        #endif
    }

    #if os(tvOS)
    private func resetJellyfinBookmark(for item: MediaItem, viewer: ServerSession) {
        let progress = catalog.resolved(item).userData
        guard (progress?.positionTicks ?? 0) > 0, progress?.played != true else { return }
        let profileRevision = accounts.activeProfileRevision
        // Jellyfin clears the selected resume point through its ordinary mark-unplayed action.
        Task {
            guard accounts.active == viewer, accounts.activeProfileRevision == profileRevision,
                  catalog.server?.session == viewer else { return }
            try? await catalog.updatePlayed(for: item, enabled: false)
        }
    }
    #endif

    private func loadFederatedActivity(_ request: FederatedActivityLoad?, row: String) async {
        guard !Task.isCancelled, request == federatedActivityLoad(for: row) else { return }
        let isResume = row == HomeLayout.resume
        guard let request else {
            if isResume { federatedResume = nil } else { federatedNextUp = nil }
            if federatedActivitySources.isEmpty { foreignActivitySelection = nil }
            return
        }
        let loader = isResume ? FederatedHomeActivity.continueWatching : .nextUp
        let snapshot = try? await loader.snapshot(sources: request.sources)
        guard !Task.isCancelled, request == federatedActivityLoad(for: row), let snapshot else { return }
        if isResume { federatedResume = (request.sources, snapshot) } else { federatedNextUp = (request.sources, snapshot) }
    }

    @ViewBuilder private func catalogShelf(_ shelf: CatalogModel.Shelf, row: String) -> some View {
        if row.hasPrefix(HomeCustomRow.linkedDiscoveredCollectionPrefix) {
            if let custom = customRows.first(where: { $0.id == row }), let owner = linkedCollectionOwner(for: custom) {
                MediaShelf(catalog: CatalogModel(session: owner), shelf: shelf,
                           open: { openLinkedCollectionItem($0, row: custom) }, seeAll: customRowAction(custom),
                           rowStyle: rowStyle, imageType: rowImageType(row))
            }
        } else {
            localCatalogShelf(shelf, row: row)
                #if os(tvOS)
                .environment(\.homeCardPresentation, cardPresentation)
                #endif
                .environment(\.showsHomeUnwatchedCount,
                             row == HomeSupplement.favoriteShows.id && cardPresentation?.hidesUnwatchedCount == false)
        }
    }

    private func localCatalogShelf(_ shelf: CatalogModel.Shelf, row: String) -> MediaShelf {
        #if os(tvOS)
        if row == HomeLayout.rewatch && rewatchLoad.honorsLibraryVisibility {
            return MediaShelf(catalog: catalog, shelf: shelf, open: openRewatchDetails,
                              rowStyle: rowStyle, imageType: rowImageType(row), scrollReturn: rewatchCardReturn)
        }
        #endif
        if row == HomeLayout.resumeAudio {
            return MediaShelf(
                catalog: catalog, shelf: shelf, open: openListeningItem, hideFromContinueWatching: hide,
                rowStyle: rowStyle, imageType: rowImageType(row),
                loadMore: listeningSnapshot?.nextOffset != nil ? loadMoreListening : nil,
                loadingMore: listeningPageTask != nil, retryingMore: listeningPageFailed,
                loadMoreIdentifier: "home.listening.loadMore", hideActionTitle: "Hide from Continue Listening"
            )
        }

        if let section = HomeSupplement.allCases.first(where: { $0.id == row }),
           let paging = favoriteShelf(for: section) {
            let removeFromFavorites: ((MediaItem) -> Void)?
            let playHomeItem: ((MediaItem) -> Void)?
            let openSeries: ((MediaItem) -> Void)?
            let returnFocus: Binding<String?>?
            #if os(tvOS)
            if isCurrentLocalFavoriteShelf(paging.scope) {
                removeFromFavorites = { changeLocalFavorite($0, scope: .shelf(paging.scope), enabled: false) }
                let supportsPlayback = section == .favoriteMovies || section == .favoriteEpisodes
                playHomeItem = supportsPlayback && catalogPlayFromHome != nil && federatedActivitySources.isEmpty
                    ? { playLocalHomeItem($0, scope: .shelf(paging.scope)) } : nil
                let favoriteFocus = localScopedCardReturnFocus(.shelf(paging.scope))
                if let episodeScope = localHomeEpisodeScope(for: row), catalogOpenFullDetails != nil {
                    openSeries = { openLocalEpisodeSeries($0, scope: episodeScope) }
                    returnFocus = localHomeCardReturnFocus(for: row, fallback: favoriteFocus)
                } else {
                    openSeries = nil
                    returnFocus = favoriteFocus
                }
            } else {
                removeFromFavorites = nil
                playHomeItem = nil
                openSeries = nil
                returnFocus = nil
            }
            #else
            removeFromFavorites = nil
            playHomeItem = nil
            openSeries = nil
            returnFocus = nil
            #endif
            return MediaShelf(
                catalog: catalog, shelf: shelf, open: open,
                rowStyle: rowStyle, imageType: rowImageType(row),
                loadMore: paging.hasFailure ? { loadMoreFavoriteShelf(section) } : nil,
                loadingMore: paging.request != nil, retryingMore: paging.hasFailure,
                loadMoreIdentifier: "home.favorites.retryPage",
                onItemFocused: { loadMoreFavoriteShelf(section, focusedID: $0) },
                removeFromFavorites: removeFromFavorites, playHomeItem: playHomeItem, openSeries: openSeries,
                returnFocus: returnFocus
            )
        }

        if let scope = currentGenreShelfScope(row), let paging = genreShelfPaging[row], paging.scope == scope {
            return MediaShelf(
                catalog: catalog, shelf: shelf, open: open,
                seeAll: customRows.first { $0.id == row }.map(customRowAction),
                rowStyle: rowStyle, imageType: rowImageType(row),
                loadMore: paging.hasFailure ? { loadMoreGenreShelf(row, title: shelf.title) } : nil,
                loadingMore: paging.request != nil, retryingMore: paging.hasFailure,
                loadMoreIdentifier: "home.genres.retryPage",
                onItemFocused: { loadMoreGenreShelf(row, title: shelf.title, focusedID: $0) }
            )
        }

        let activityRow = activityPagingScopes.keys.first { $0.shelfID == row }
        let paging = activityRow.flatMap { currentActivityPaging(for: $0) }
        let loadMore: (() -> Void)? = if let activityRow, paging?.canLoadMore == true {
            { loadMoreActivity(activityRow) }
        } else {
            nil
        }
        let isActivity = row == HomeLayout.resume || row == HomeLayout.nextUp
        let playsOnSelect = isActivity && playsActivityOnSelect
        #if os(iOS)
        let supportsActivityPlaybackMenu = UIDevice.current.userInterfaceIdiom == .phone
        #elseif os(tvOS)
        let supportsActivityPlaybackMenu = true
        #else
        let supportsActivityPlaybackMenu = false
        #endif
        let offersAlternatePlayback = supportsActivityPlaybackMenu && isActivity && !playsOnSelect
            && allowsActivityAction && catalogPlayFromHome != nil && catalog.server?.session.kind == .jellyfin
        let changeLatestFavorite: ((MediaItem, Bool) -> Void)?
        let playHomeItem: ((MediaItem) -> Void)?
        let openSeries: ((MediaItem) -> Void)?
        let markActivityWatched: ((MediaItem) -> Void)?
        let returnFocus: Binding<String?>?
        #if os(tvOS)
        if let episodeScope = localHomeEpisodeScope(for: row) {
            openSeries = catalogOpenFullDetails == nil ? nil : { openLocalEpisodeSeries($0, scope: episodeScope) }
            markActivityWatched = mergesActivity ? nil : { markLocalHomeEpisodeWatched($0, scope: episodeScope) }
        } else {
            openSeries = nil
            markActivityWatched = nil
        }
        if let latestScope = latestMovieScope(for: row) {
            changeLatestFavorite = { changeLocalFavorite($0, scope: .latest(latestScope), enabled: $1) }
            playHomeItem = catalogPlayFromHome == nil ? nil : { playLocalHomeItem($0, scope: .latest(latestScope)) }
            returnFocus = localScopedCardReturnFocus(.latest(latestScope))
        } else {
            changeLatestFavorite = nil
            playHomeItem = nil
            returnFocus = openSeries == nil && markActivityWatched == nil ? nil : localHomeCardReturnFocus(for: row)
        }
        #else
        changeLatestFavorite = nil
        playHomeItem = nil
        openSeries = nil
        markActivityWatched = nil
        returnFocus = nil
        #endif
        let openCard: (MediaItem) -> Void
        let scrollReturn: Binding<String?>?
        #if os(iOS) || os(tvOS)
        if let recommendationReturn = recommendationCardReturn(in: row) {
            openCard = { openRecommendation($0, in: row) }
            scrollReturn = recommendationReturn
        } else {
            openCard = playsOnSelect ? playActivityItem : open
            scrollReturn = nil
        }
        #else
        openCard = playsOnSelect ? playActivityItem : open
        scrollReturn = nil
        #endif
        return MediaShelf(
            catalog: catalog, shelf: shelf, open: openCard,
            openDetails: playsOnSelect ? openActivityDetails : nil,
            playFromMenu: offersAlternatePlayback ? playActivityItem : nil,
            hideFromContinueWatching: row == HomeLayout.resume && !kidsModePolicy.enabled ? hideVideoActivity : nil,
            canHideFromContinueWatching: canHideFromContinueWatching,
            hideFromNextUp: isActivity && allowsJellyfinNextUpDismissal ? hideNextUpActivity : nil,
            seeAll: customRows.first { $0.id == row }.map(customRowAction),
            rowStyle: rowStyle, imageType: rowImageType(row),
            loadMore: loadMore,
            loadingMore: paging?.request != nil || (paging != nil && catalog.loadingHome),
            preservesPlaylistOccurrences: row.hasPrefix(HomeCustomRow.discoveredPlaylistPrefix),
            retryingMore: paging?.hasFailure == true,
            loadMoreIdentifier: activityRow == .standaloneResume ? "home.resume.loadMore" : "home.activity.loadMore",
            seeAllCard: localLatestSeeAll(for: row), changeLatestFavorite: changeLatestFavorite, playHomeItem: playHomeItem,
            openSeries: openSeries,
            markActivityWatched: markActivityWatched, returnFocus: returnFocus, scrollReturn: scrollReturn
        )
    }

    #if os(tvOS)
    private func localHomeEpisodeScope(for row: String) -> LocalHomeEpisodeScope? {
        guard allowsActivityAction, federatedActivitySources.isEmpty, layout.isEnabled(row: row, accountID: accountID),
              let session = catalog.server?.session, session.kind == .jellyfin, !session.token.isEmpty else { return nil }
        if row == HomeLayout.resume || row == HomeLayout.nextUp {
            return .init(row: row, session: session, profileRevision: accounts.activeProfileRevision)
        }
        guard row == HomeSupplement.favoriteEpisodes.id,
              let shelf = favoriteShelf(for: .favoriteEpisodes), isCurrentLocalFavoriteShelf(shelf.scope) else { return nil }
        return .init(row: row, session: session, profileRevision: accounts.activeProfileRevision, favoriteShelf: shelf.scope)
    }

    private func isCurrentLocalHomeEpisode(_ selection: LocalHomeEpisodeSelection) -> Bool {
        let row = selection.scope.row
        return localHomeEpisodeScope(for: row) == selection.scope &&
            visibleShelves[row]?.items.contains {
                $0.type == "Episode" && $0.id == selection.episodeID && $0.seriesID == selection.seriesID
            } == true
    }

    private func openLocalEpisodeSeries(_ episode: MediaItem, scope: LocalHomeEpisodeScope) {
        guard atCatalogRoot, !openingEpisodeSeries, episode.type == "Episode",
              let seriesID = episode.seriesID, !seriesID.isEmpty, seriesID != episode.id,
              let openDetails = catalogOpenFullDetails else { return }
        let selection = LocalHomeEpisodeSelection(scope: scope, episodeID: episode.id, seriesID: seriesID)
        guard isCurrentLocalHomeEpisode(selection) else { return }
        openingEpisodeSeries = true
        Task {
            defer { openingEpisodeSeries = false }
            do {
                let series = try await catalog.details(for: MediaItem(id: seriesID, name: "", type: "Series"))
                try Task.checkCancellation()
                guard atCatalogRoot, isCurrentLocalHomeEpisode(selection) else { return }
                guard series.type == "Series" else { throw MediaServerError.invalidResponse }
                localHomeCardReturn = .init(scope: scope, itemID: selection.episodeID, expectedSeriesID: seriesID, ready: false)
                openDetails(series)
            } catch {
                guard !Task.isCancelled, atCatalogRoot, isCurrentLocalHomeEpisode(selection) else { return }
                unavailableEpisodeSeries = selection
            }
        }
    }

    private func markLocalHomeEpisodeWatched(_ episode: MediaItem, scope: LocalHomeEpisodeScope) {
        guard atCatalogRoot, scope.favoriteShelf == nil, !mergesActivity, !markingEpisodeWatched, !catalog.loadingHome,
              episode.type == "Episode", catalog.resolved(episode).userData?.played != true,
              let seriesID = episode.seriesID, !seriesID.isEmpty, seriesID != episode.id,
              let index = visibleShelves[scope.row]?.items.firstIndex(where: { $0.id == episode.id }) else { return }
        let selection = LocalHomeEpisodeSelection(scope: scope, episodeID: episode.id, seriesID: seriesID)
        guard isCurrentLocalHomeEpisode(selection) else { return }
        let homeRevision = catalog.homeRevision
        let windowRevision = catalog.homeNextUpWindowRevision
        func isCurrentScope() -> Bool {
            atCatalogRoot && !mergesActivity && localHomeEpisodeScope(for: scope.row) == scope
                && (scope.row != HomeLayout.nextUp || windowRevision == catalog.homeNextUpWindowRevision)
        }
        func isCurrentSelection() -> Bool {
            isCurrentScope() && homeRevision == catalog.homeRevision && isCurrentLocalHomeEpisode(selection)
        }
        markingEpisodeWatched = true
        Task {
            defer { markingEpisodeWatched = false }
            do {
                try await catalog.markJellyfinEpisodeWatched(
                    itemID: selection.episodeID, seriesID: selection.seriesID, isCurrent: isCurrentSelection
                )
                guard isCurrentSelection() else { return }
                await catalog.loadHome(force: true, whileCurrent: isCurrentScope)
                guard isCurrentScope() else { return }
                let remaining = (visibleShelves[scope.row]?.items ?? []).filter { $0.id != selection.episodeID }
                guard !remaining.isEmpty else { return }
                let neighbor = remaining[min(index, remaining.count - 1)]
                let target = scope.row == HomeLayout.nextUp ? remaining.first { $0.seriesID == seriesID } ?? neighbor : neighbor
                localHomeCardReturn = .init(scope: scope, itemID: target.id, ready: true)
            } catch where !Task.isCancelled && isCurrentSelection() {
                failedEpisodeWatch = selection
            } catch {}
        }
    }

    private var episodeWatchAlert: Binding<Bool> {
        Binding {
            guard atCatalogRoot, !mergesActivity, let failedEpisodeWatch else { return false }
            return isCurrentLocalHomeEpisode(failedEpisodeWatch)
        } set: { shown in
            guard !shown, let failedEpisodeWatch else { return }
            if atCatalogRoot, !mergesActivity, isCurrentLocalHomeEpisode(failedEpisodeWatch) {
                localHomeCardReturn = .init(scope: failedEpisodeWatch.scope, itemID: failedEpisodeWatch.episodeID,
                                            expectedSeriesID: failedEpisodeWatch.seriesID, ready: true)
            }
            self.failedEpisodeWatch = nil
        }
    }

    private var unavailableEpisodeSeriesAlert: Binding<Bool> {
        Binding {
            guard atCatalogRoot, let unavailableEpisodeSeries else { return false }
            return isCurrentLocalHomeEpisode(unavailableEpisodeSeries)
        } set: { shown in
            guard !shown, let unavailableEpisodeSeries else { return }
            if atCatalogRoot, isCurrentLocalHomeEpisode(unavailableEpisodeSeries) {
                localHomeCardReturn = .init(scope: unavailableEpisodeSeries.scope, itemID: unavailableEpisodeSeries.episodeID,
                                            expectedSeriesID: unavailableEpisodeSeries.seriesID, ready: true)
            }
            self.unavailableEpisodeSeries = nil
        }
    }

    private func localHomeCardReturnFocus(for row: String, fallback: Binding<String?>? = nil) -> Binding<String?> {
        let seriesFocus = Binding<String?> {
            guard atCatalogRoot, let target = localHomeCardReturn, target.ready, target.scope.row == row,
                  localHomeEpisodeScope(for: row) == target.scope,
                  let item = visibleShelves[row]?.items.first(where: { $0.id == target.itemID }) else { return nil }
            if let expectedSeriesID = target.expectedSeriesID,
               item.type != "Episode" || item.seriesID != expectedSeriesID { return nil }
            return target.itemID
        } set: { value in
            if value == nil, localHomeCardReturn?.scope.row == row { localHomeCardReturn = nil }
        }
        guard let fallback else { return seriesFocus }
        return Binding {
            seriesFocus.wrappedValue ?? fallback.wrappedValue
        } set: { value in
            if seriesFocus.wrappedValue != nil {
                seriesFocus.wrappedValue = value
            } else {
                fallback.wrappedValue = value
            }
        }
    }
    #endif

    private func localLatestLibrary(for row: String) -> MediaItem? {
        guard HomeLayout.isLatestInLibrary(row), allowsLibraryListDiscovery,
              let session = catalog.server?.session, accounts.active == session,
              federatedActivitySources.isEmpty, layout.latestOptions(accountID: accountID) == .init(),
              layout.isEnabled(row: row, accountID: accountID),
              catalog.shelves.contains(where: { $0.id == row && !$0.items.isEmpty }),
              let library = catalog.libraries.first(where: { HomeLayout.latestInLibrary($0.id) == row }),
              library.type == "CollectionFolder",
              ["movies", "tvshows"].contains(library.collectionType?.lowercased() ?? "") else { return nil }
        return library
    }

    private func localLatestSeeAll(for row: String) -> NativeHomeRowSeeAll? {
        guard let library = localLatestLibrary(for: row) else { return nil }
        let revision = accounts.activeProfileRevision
        let returnFocus = Binding {
            guard atCatalogRoot, let target = latestLibraryFocusReturn, target.ready else { return false }
            return target.row == row && target.profileRevision == revision && accounts.activeProfileRevision == revision
        } set: { ready in
            if !ready, latestLibraryFocusReturn?.row == row { latestLibraryFocusReturn = nil }
        }
        return .init(libraryName: library.name, identifier: "home.latest.see-all.\(library.id)", returnFocus: returnFocus) {
            guard atCatalogRoot, accounts.activeProfileRevision == revision,
                  let current = localLatestLibrary(for: row), current.id == library.id else { return }
            latestLibraryFocusReturn = .init(row: row, profileRevision: revision)
            open(current)
        }
    }

    private func playActivityItem(_ item: MediaItem) {
        guard allowsActivityAction else { return }
        let resolved = catalog.resolved(item)
        if let catalogPlayFromHome, let playable = NativeMediaBarActivation.activityPlayableItem(resolved, policy: kidsModePolicy) {
            #if os(iOS)
            if UIDevice.current.userInterfaceIdiom == .phone, federatedActivitySources.isEmpty,
               let owner = catalog.server?.session, owner.kind == .jellyfin, owner == accounts.active, !owner.token.isEmpty,
               EpisodeQueuePlanner.isEligible(playable) {
                let revision = accounts.activeProfileRevision
                catalogPlayFromHome(.init(item: playable, accountID: owner.accountID, source: .ownedJellyfinActivityEpisode) {
                    accounts.active == owner && catalog.server?.session == owner && accounts.activeProfileRevision == revision
                        && !accounts.kidsMode.isEnabled
                })
                return
            }
            #endif
            catalogPlayFromHome(.init(item: playable, accountID: accountID, source: .activity))
        } else {
            open(resolved)
        }
    }

    private func openActivityDetails(_ item: MediaItem) {
        guard allowsActivityAction else { return }
        let resolved = catalog.resolved(item)
        if let catalogOpenFullDetails { catalogOpenFullDetails(resolved) }
        else { open(resolved) }
    }

    private func recentShelf(_ shelf: FederatedHomeLatest.Row, section: RecentHomeSection) -> some View {
        FederatedHomeLatestShelf(row: shelf, catalog: catalog, loading: federatedLatestPages[shelf.id] != nil,
                                 open: openFederatedHomeHit, browse: { browseLatestLibrary(shelf) },
                                 loadMore: { loadMoreRecentShelf(shelf, section: section) }, rowStyle: rowStyle,
                                 imageType: rowImageType(section == .released ? HomeLayout.recentlyReleased : shelf.id))
    }

    private func loadRecentShelves(_ section: RecentHomeSection) async {
        guard !Task.isCancelled else { return }
        cancelLatestPages(in: section)
        guard let request = recentLoad(for: section) else { recentShelves[section] = nil; return }
        let rows = try? await FederatedHomeLatest().rows(sources: request.activity.sources, options: request.options, kind: request.kind)
        guard !Task.isCancelled, request == recentLoad(for: section), let rows else { return }
        recentShelves[section] = (request, rows)
    }

    private func loadMoreRecentShelf(_ row: FederatedHomeLatest.Row, section: RecentHomeSection) {
        guard let request = recentLoad(for: section), recentShelves[section]?.request == request,
              let source = row.continuation, source.canLoadMore,
              request.activity.sources.contains(source.session), federatedLatestPages[row.id] == nil else { return }

        let id = UUID()
        let task = Task {
            defer {
                if federatedLatestPages[row.id]?.id == id { federatedLatestPages[row.id] = nil }
            }
            guard !Task.isCancelled, let updated = try? await FederatedHomeLatest().extend(row, authorized: request.activity.sources),
                  !Task.isCancelled, request == recentLoad(for: section), var shelves = recentShelves[section], shelves.request == request,
                  let index = shelves.rows.firstIndex(where: { $0.id == row.id && $0.continuation == source }) else { return }
            shelves.rows[index] = updated
            recentShelves[section] = shelves
        }
        federatedLatestPages[row.id] = FederatedLatestPage(id: id, section: section, task: task)
    }

    private func cancelLatestPages(in section: RecentHomeSection? = nil) {
        for (id, page) in federatedLatestPages where section == nil || page.section == section {
            page.task.cancel()
            federatedLatestPages[id] = nil
        }
    }

    private func browseLatestLibrary(_ row: FederatedHomeLatest.Row) {
        guard let source = row.continuation, source.showsLibraryLink,
              recentLoad(for: .added)?.activity.sources.contains(source.session) == true else { return }
        let library = source.library.type == "CollectionFolder" ? source.library
            : MediaItem(id: source.library.id, name: source.library.name, type: "CollectionFolder", collectionType: source.library.collectionType)
        openFederatedHomeHit(.init(session: source.session, item: library))
    }

    private func openLinkedCollectionItem(_ item: MediaItem, row: HomeCustomRow) {
        guard let owner = linkedCollectionOwner(for: row) else { return }
        openFederatedHomeHit(.init(session: owner, item: item))
    }

    private func openFederatedHomeHit(_ hit: FederatedSearch.Hit) {
        if !kidsModePolicy.enabled, hit.session == catalog.server?.session, hit.session == accounts.active {
            open(catalog.resolved(hit.item))
        } else if federatedActivitySources.contains(hit.session) {
            foreignActivitySelection = accounts.federatedTitleSelection(hit)
        }
    }

    private func playFederatedActivityItem(_ hit: FederatedSearch.Hit) {
        guard playsActivityOnSelect else { return }
        playAuthorizedFederatedActivityItem(hit)
    }

    private var offersFederatedActivityPlaybackMenu: Bool {
        #if os(tvOS)
        allowsActivityAction && !playsActivityOnSelect && catalogPlayFromHome != nil && catalog.server?.session.kind == .jellyfin
        #else
        false
        #endif
    }

    private func playFederatedActivityFromMenu(_ hit: FederatedSearch.Hit) {
        guard offersFederatedActivityPlaybackMenu, hit.session.kind == .jellyfin else { return }
        playAuthorizedFederatedActivityItem(hit)
    }

    private func playAuthorizedFederatedActivityItem(_ hit: FederatedSearch.Hit) {
        guard federatedActivitySources.contains(hit.session) else { return }
        if hit.session == catalog.server?.session {
            playActivityItem(hit.item)
        } else if NativeMediaBarActivation.activityPlayableItem(hit.item, policy: kidsModePolicy) != nil {
            foreignActivitySelection = accounts.federatedTitleSelection(hit, playsOnOpen: true)
            rememberFederatedActivityFocus(for: hit)
        } else {
            openFederatedHomeHit(hit)
        }
    }

    private var federatedActivityReturnFocus: Binding<FederatedSearch.Hit.ID?>? {
        #if os(tvOS)
        guard catalog.server?.session.kind == .jellyfin else { return nil }
        return Binding {
            atCatalogRoot && foreignActivitySelection == nil ? federatedActivityFocusTarget : nil
        } set: { target in
            federatedActivityFocusTarget = target
        }
        #else
        return nil
        #endif
    }

    private func rememberFederatedActivityFocus(for hit: FederatedSearch.Hit) {
        #if os(tvOS)
        guard catalog.server?.session.kind == .jellyfin, hit.session.kind == .jellyfin,
              foreignActivitySelection?.hit.id == hit.id else { return }
        federatedActivityFocusTarget = hit.id
        #endif
    }

    private func openFederatedActivityDetails(_ hit: FederatedSearch.Hit) {
        if hit.session == catalog.server?.session {
            openActivityDetails(hit.item)
        } else {
            #if os(tvOS)
            if catalog.server?.session.kind == .jellyfin, hit.session.kind == .jellyfin,
               federatedActivitySources.contains(hit.session),
               NativeMediaBarActivation.activityPlayableItem(hit.item, policy: kidsModePolicy) != nil {
                foreignActivitySelection = accounts.federatedTitleSelection(hit, opensHomeActivityDetails: true)
            } else {
                openFederatedHomeHit(hit)
            }
            #else
            openFederatedHomeHit(hit)
            #endif
            rememberFederatedActivityFocus(for: hit)
        }
    }

    private func saveVisibility(_ visibility: HomeVisibility) {
        if catalog.isDemo {
            demoVisibility = visibility
        } else {
            hiddenTitles = visibility.data
        }
    }

    private func loadFeaturedSource(_ request: FeaturedSourceLoad?) async {
        guard let request, let server = catalog.server, request.session == server.session else {
            featuredSource = nil
            return
        }
        guard featuredSource?.0 != request else { return }
        let outside: [NativeMediaBarSlide]
        if let external = request.external, external.context.session == request.session {
            let client = ExternalChartsClient(context: external.context, libraryIndex: catalog.externalChartLibraryIndex)
            outside = (try? await NativeMediaBarExternalSources.load(settings: request.settings, charts: external.charts,
                                                                      client: client, location: external.location)) ?? []
        } else {
            outside = []
        }
        guard !Task.isCancelled, featuredSourceLoad == request else { return }
        let includesLibrary = outside.isEmpty || !request.settings.libraryIDs.isEmpty || !request.settings.collectionIDs.isEmpty
        let local = includesLibrary ? ((try? await server.mediaBarTitles(request.settings, hidesWatched: request.hidesWatched)) ?? []) : []
        guard !Task.isCancelled, featuredSourceLoad == request else { return }
        featuredSource = (request, NativeMediaBarExternalSources.combine(library: local.map(NativeMediaBarSlide.local),
                                                                         outside: outside, includesLibrary: includesLibrary,
                                                                         count: request.settings.itemCount))
    }

    private func loadFeaturedReleases(_ request: FeaturedReleaseLoad?) async {
        guard let request, let server = catalog.server, request.session == server.session,
              featuredReleases?.0 != request else { return }
        let badges = await server.mediaBarReleaseBadges(seriesIDs: request.seriesIDs, days: request.days)
        guard !Task.isCancelled, featuredReleaseLoad == request else { return }
        featuredReleases = (request, badges)
    }

    private func loadFeaturedRatings(_ request: FeaturedRatingsLoad?) async {
        guard let request, featuredRatings?.0 != request else { return }
        let scores = await MediaBarMDBListClient(context: request.context).load(request.titles)
        guard !Task.isCancelled, featuredRatingsLoad == request else { return }
        featuredRatings = (request, scores)
    }

    private func openFeatured(_ slide: NativeMediaBarSlide) {
        if let item = slide.localItem {
            open(catalog.resolved(item))
        } else if slide.chartTitle != nil, let context = discoverContext, context.session == catalog.server?.session {
            featuredOutsideTitle = slide
        }
    }

    private func playFeatured(_ slide: NativeMediaBarSlide) {
        guard let catalogPlayFromHome, catalog.isDemo || accounts.active == catalog.server?.session,
              let item = NativeMediaBarActivation.playableItem(from: slide, policy: kidsModePolicy) else { return }
        catalogPlayFromHome(.init(item: catalog.resolved(item), accountID: accountID))
    }

    private func featuredBar(height: CGFloat) -> some View {
        let preferences = NativeMediaBarPreferences(data: mediaBarData)
        return NativeHomeMediaBar(catalog: catalog, titles: featuredTitles, mode: mediaBarMode,
                           height: height, inset: CatalogLayout.inset, options: preferences.rotation(for: accountID),
                           previewOptions: preferences.preview(for: accountID), releaseBadges: featuredReleaseBadges,
                           ratingOptions: preferences.ratingPresentation(for: accountID), ratingScores: featuredRatingScores,
                           browsingHome: allowsFeaturedRotation && !editingLayout, open: openFeatured,
                           play: catalogPlayFromHome == nil ? nil : playFeatured, selection: $featuredSelection)
    }

    private var heroHeight: CGFloat {
        #if os(tvOS)
        return 475
        #else
        return sizeClass == .regular ? 390 : 258
        #endif
    }
}

struct HomeLayoutEditor: View {
    struct Row: Identifiable {
        let id: String
        let title: String
    }

    private enum DisabledRowGroup: String, CaseIterable {
        case general, collections, favorites, genresAndStudios, playlists, seerr
        case tmdb, streamingServices, mdblist, justWatch, letterboxd, externalLists

        var title: LocalizedStringResource {
            switch self {
            case .general: LocalizedStringResource("General")
            case .collections: LocalizedStringResource("Collections")
            case .favorites: LocalizedStringResource("Favorites")
            case .genresAndStudios: LocalizedStringResource("Genres and Studios")
            case .playlists: LocalizedStringResource("Playlists")
            case .seerr: "Seerr"
            case .tmdb: "TMDB"
            case .streamingServices: LocalizedStringResource("Streaming Services")
            case .mdblist: "MDBList"
            case .justWatch: "JustWatch"
            case .letterboxd: "Letterboxd"
            case .externalLists: LocalizedStringResource("External Lists")
            }
        }
    }

    let accountID: String
    let rows: [Row]
    var includesRecommendations = true
    var customCatalog: CatalogModel? = nil
    var includesReleaseOptions = false
    var includesCalendarSeeAllCard = false
    var externalRowsFeature: ExternalHomeRowsFeature? = nil
    var moonbaseOrderEndpoint: URL? = nil
    var includesLatestOptions = false
    var includesSeasonalOptions = false
    var includesActivityMerge = false
    var includesActivityAction = false
    var includesLibraryListDiscovery = false
    var imageTypeRows: [Row] = []
    var allowsRowImageSync = false
    var retryRowImageSync: () -> Void = {}
    var allowsSeasonalSync = false
    var retrySeasonalSync: () -> Void = {}
    var activityGroupingSyncContext: MoonbaseFeatureContext? = nil
    var homeSettingsAccounts: Accounts? = nil
    var onLatestSettingsSaved: (() async -> Void)? = nil
    @State private var liveTVProbe: (HomeLiveTV.Scope, HomeLiveTV.Availability)?
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @Environment(\.dismiss) private var dismiss
    @State private var expandedRowGroups: Set<DisabledRowGroup> = []
    #if os(tvOS)
    private enum RowFocus: Hashable {
        case visibility(String), up(String), down(String), group(DisabledRowGroup), addCustomRow, collectionDiscovery
        case libraryListEpisodes(LibraryListKind), playlistDiscovery, genreDiscovery
        case favoriteRowsDisplay, studioDisplay, studioSettings
        case libraryListSort(LibraryListSortRoute)
    }

    private enum LibraryListSortRoute: Hashable {
        case field(LibraryListKind), direction(LibraryListKind), genreField, genreDirection
        case favoriteField, favoriteDirection

        var title: LocalizedStringResource {
            switch self {
            case .field(.collection): LocalizedStringResource("Collections Row Sorting")
            case .field(.playlist): LocalizedStringResource("Playlist Row Sorting")
            case .genreField: LocalizedStringResource("Genres Row Sorting")
            case .favoriteField: LocalizedStringResource("Favorites Row Sorting")
            case .direction, .genreDirection, .favoriteDirection: LocalizedStringResource("Sort Order")
            }
        }

        var identifier: String {
            switch self {
            case .field(let kind):
                return kind == .playlist ? "home.playlists.sort" : "home.collections.sort"
            case .direction(let kind):
                return kind == .playlist ? "home.playlists.sort-order" : "home.collections.sort-order"
            case .genreField: return "home.genres.sort"
            case .genreDirection: return "home.genres.sort-order"
            case .favoriteField: return "home.favorites.sort"
            case .favoriteDirection: return "home.favorites.sort-order"
            }
        }
    }

    @FocusState private var rowFocus: RowFocus?
    @State private var visibilityFocusTarget: RowFocus?
    @State private var showsCustomRowPicker = false
    @State private var showsStudioSettings = false
    @State private var libraryListSortRoute: LibraryListSortRoute?
    @Environment(\.resetFocus) private var resetFocus
    @Namespace private var editorFocusScope
    #endif

    private var layout: HomeLayout { HomeLayout(data: layoutData) }

    private var liveTVSettingsScope: HomeLiveTV.Scope? {
        guard let accounts = homeSettingsAccounts, let session = customCatalog?.server?.session,
              session.accountID == accountID else { return nil }
        return HomeLiveTV.scope(session: session, accounts: accounts)
    }

    private var liveTVAvailability: HomeLiveTV.Availability {
        guard let (scope, availability) = liveTVProbe, scope == liveTVSettingsScope else { return .unavailable }
        return availability
    }

    private func checkLiveTVAvailability(_ scope: HomeLiveTV.Scope?) async {
        guard let scope else { liveTVProbe = nil; return }
        let client = LiveTVClient(session: scope.session)
        let availability = await HomeLiveTV.availability(authorized: { scope == liveTVSettingsScope },
                                                         hasLineup: client.hasHomeLineup, hasAiring: client.hasHomeAiring)
        guard !Task.isCancelled, scope == liveTVSettingsScope else { return }
        liveTVProbe = (scope, availability)
    }

    private var supportsNextUpWindow: Bool {
        guard let provider = customCatalog?.server?.session.kind else { return false }
        return HomeNextUpWindow.supports(provider)
    }

    private var usesTVJellyfinRows: Bool {
        #if os(tvOS)
        customCatalog?.server?.session.kind == .jellyfin
        #else
        false
        #endif
    }

    private func disabledRowGroup(_ id: String) -> DisabledRowGroup {
        if let supplement = HomeSupplement.allCases.first(where: { $0.id == id }) {
            switch supplement {
            case .collections: return .collections
            case .playlists: return .playlists
            default: return .favorites
            }
        }
        if id == HomeLayout.genres || id == HomeLayout.studios || id.hasPrefix(HomeCustomRow.discoveredGenrePrefix) {
            return .genresAndStudios
        }
        if HomeCustomRow.isDiscoveredCollection(id) { return .collections }
        if id.hasPrefix(HomeCustomRow.discoveredPlaylistPrefix) { return .playlists }
        if id.hasPrefix(SeerrManagedShelf.homeRowPrefix) || HomeReleaseSection(rawValue: id) != nil { return .seerr }
        if let custom = layout.customRows(accountID: accountID).first(where: { $0.id == id }) {
            switch custom.source {
            case .collection, .discoveredCollection, .linkedDiscoveredCollection: return .collections
            case .playlist, .discoveredPlaylist: return .playlists
            case .genre, .discoveredGenre: return .genresAndStudios
            }
        }
        guard id.hasPrefix(ExternalChart.homeRowPrefix) else { return .general }
        let charts = ExternalChart.catalog + layout.externalRows(accountID: accountID).map(\.chart)
        guard let chart = charts.first(where: { $0.homeRowID == id }) else { return .externalLists }
        if chart.type.hasPrefix("provider_") { return .streamingServices }
        switch chart.group {
        case .tmdb: return .tmdb
        case .mdblist: return .mdblist
        case .justWatch: return .justWatch
        case .letterboxd: return .letterboxd
        }
    }

    @ViewBuilder
    private func preferFirstRowFocus<Content: View>(_ content: Content, enabled: [String], firstGroup: DisabledRowGroup?) -> some View {
        #if os(tvOS)
        if usesTVJellyfinRows {
            let initial = enabled.first.map(RowFocus.visibility) ?? firstGroup.map(RowFocus.group)
            ScrollViewReader { scroll in
                content.defaultFocus($rowFocus, visibilityFocusTarget ?? initial, priority: .userInitiated)
                    .focusScope(editorFocusScope)
                    .task(id: visibilityFocusTarget) {
                        guard let target = visibilityFocusTarget else { return }
                        await Task.yield()
                        guard !Task.isCancelled, visibilityFocusTarget == target else { return }
                        scroll.scrollTo(target, anchor: .center)
                        await Task.yield()
                        guard !Task.isCancelled, visibilityFocusTarget == target else { return }
                        resetFocus(in: editorFocusScope)
                        rowFocus = target
                        visibilityFocusTarget = nil
                    }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }

    private func changeVisibility(_ enabled: Bool, row: Row, enabledOrder: [String], leaving: [String], defaults: [String]) {
        guard layout.isEnabled(row: row.id, accountID: accountID) != enabled else { return }
        update { layout in
            if enabled, let last = enabledOrder.last {
                layout.move(row: row.id, after: last, defaults: defaults, accountID: accountID,
                            moonbaseOrderEndpoint: moonbaseOrderEndpoint)
            }
            if usesTVJellyfinRows, row.id == HomeLayout.studios {
                layout.setStudioRowEnabledInLayout(enabled, accountID: accountID)
            } else if usesTVJellyfinRows, disabledRowGroup(row.id) == .favorites {
                layout.setFavoriteRowEnabledInLayout(enabled, row: row.id, accountID: accountID)
            } else {
                layout.setEnabled(enabled, row: row.id, accountID: accountID)
            }
        }
        #if os(tvOS)
        guard let index = leaving.firstIndex(of: row.id) else { return }
        if let neighbor = leaving.dropFirst(index + 1).first ?? leaving.prefix(index).last {
            visibilityFocusTarget = .visibility(neighbor)
        } else {
            visibilityFocusTarget = enabled ? .visibility(row.id) : .group(disabledRowGroup(row.id))
        }
        #endif
    }

    private func rowVisibility(_ row: Row, availability: HomeLiveTV.Availability, onChange: @escaping (Bool) -> Void) -> some View {
        Toggle(row.title, isOn: Binding(
            get: { layout.isEnabled(row: row.id, accountID: accountID) },
            set: onChange
        ))
        .disabled(row.id == HomeLayout.onNow && availability != .airing)
        .accessibilityIdentifier("home.row.\(row.id)")
    }

    private func removeRow(_ id: String, onRemove: @escaping () -> Void = {}) -> some View {
        Button("Remove Row", systemImage: "trash", role: .destructive) {
            update { $0.removeCustomRow(id, accountID: accountID) }
            onRemove()
        }
    }

    private func groupedRemoveRow(_ id: String, leaving: [String]) -> some View {
        HStack {
            removeRow(id) {
                #if os(tvOS)
                if let index = leaving.firstIndex(of: id),
                   let neighbor = leaving.dropFirst(index + 1).first ?? leaving.prefix(index).last {
                    visibilityFocusTarget = .visibility(neighbor)
                }
                #endif
            }
            .accessibilityIdentifier("home.row.remove.\(id)")
        }
        .buttonStyle(.bordered)
        #if os(tvOS)
        .focusSection()
        #endif
    }

    @ViewBuilder
    private func rowMoveButtons(_ id: String, order: [String], defaults: [String]) -> some View {
        let moveIndex = order.firstIndex(of: id)
        let previous = moveIndex.flatMap { $0 > 0 ? order[$0 - 1] : nil }
        let next = moveIndex.flatMap { order.dropFirst($0 + 1).first }
        let moveUp = Button("Move Up", systemImage: "arrow.up") {
            guard let previous else { return }
            update {
                $0.move(row: id, aheadOf: previous, defaults: defaults, accountID: accountID,
                        moonbaseOrderEndpoint: moonbaseOrderEndpoint)
            }
            #if os(tvOS)
            if usesTVJellyfinRows { rowFocus = moveIndex == 1 ? .down(id) : .up(id) }
            #endif
        }
        .disabled(previous == nil)
        let moveDown = Button("Move Down", systemImage: "arrow.down") {
            guard let next else { return }
            update { layout in
                if usesTVJellyfinRows {
                    layout.move(row: id, after: next, defaults: defaults, accountID: accountID,
                                moonbaseOrderEndpoint: moonbaseOrderEndpoint)
                } else {
                    layout.move(row: next, aheadOf: id, defaults: defaults, accountID: accountID,
                                moonbaseOrderEndpoint: moonbaseOrderEndpoint)
                }
            }
            #if os(tvOS)
            if usesTVJellyfinRows { rowFocus = moveIndex == order.count - 2 ? .up(id) : .down(id) }
            #endif
        }
        .disabled(next == nil)
        #if os(tvOS)
        if usesTVJellyfinRows {
            moveUp.accessibilityIdentifier("home.row.move-up.\(id)").focused($rowFocus, equals: .up(id))
            moveDown.accessibilityIdentifier("home.row.move-down.\(id)").focused($rowFocus, equals: .down(id))
        } else {
            moveUp
            moveDown
        }
        #else
        moveUp
        moveDown
        #endif
    }

    private func groupedRowVisibility(_ row: Row, enabled: [String], leaving: [String], defaults: [String],
                                      availability: HomeLiveTV.Availability) -> some View {
        rowVisibility(row, availability: availability) { visible in
            changeVisibility(visible, row: row, enabledOrder: enabled, leaving: leaving, defaults: defaults)
        }
        #if os(tvOS)
        .focused($rowFocus, equals: .visibility(row.id))
        .id(RowFocus.visibility(row.id))
        #endif
    }

    @ViewBuilder
    private func groupedRows(enabled: [Row], disabled: [DisabledRowGroup: [Row]], defaults: [String],
                             customIDs: Set<String>, availability: HomeLiveTV.Availability) -> some View {
        let enabledIDs = enabled.map(\.id)
        if !enabled.isEmpty {
            Section("Enabled") {
                ForEach(enabled) { row in
                    groupedRowVisibility(row, enabled: enabledIDs, leaving: enabledIDs, defaults: defaults,
                                         availability: availability)
                    if enabled.count > 1 {
                        HStack { rowMoveButtons(row.id, order: enabledIDs, defaults: defaults) }
                            .buttonStyle(.bordered)
                            #if os(tvOS)
                            .focusSection()
                            #endif
                    }
                    if customIDs.contains(row.id) { groupedRemoveRow(row.id, leaving: enabledIDs) }
                }
            }
        }
        if !disabled.isEmpty {
            Section("Disabled") {
                ForEach(DisabledRowGroup.allCases, id: \.self) { group in
                    if let rows = disabled[group] {
                        let expanded = expandedRowGroups.contains(group)
                        Button {
                            if expandedRowGroups.remove(group) == nil { expandedRowGroups.insert(group) }
                        } label: {
                            HStack {
                                Text(group.title)
                                Spacer()
                                Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityIdentifier("home.rows.group.\(group.rawValue)")
                        .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
                        #if os(tvOS)
                        .focused($rowFocus, equals: .group(group))
                        .id(RowFocus.group(group))
                        #endif
                        if expanded {
                            ForEach(rows) { row in
                                groupedRowVisibility(row, enabled: enabledIDs, leaving: rows.map(\.id), defaults: defaults,
                                                     availability: availability)
                                if customIDs.contains(row.id) {
                                    groupedRemoveRow(row.id, leaving: rows.map(\.id))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func addCustomRowControl(catalog: CatalogModel, server: MediaServer) -> some View {
        let link = NavigationLink {
            HomeCustomRowPicker(catalog: catalog, server: server, accountID: accountID)
        } label: {
            Label("Add a Home Row", systemImage: "plus")
        }
        .accessibilityIdentifier("home.custom.add")
        #if os(tvOS)
        if usesTVJellyfinRows {
            Button {
                showsCustomRowPicker = true
            } label: {
                HStack {
                    Label("Add a Home Row", systemImage: "plus")
                    Spacer()
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityIdentifier("home.custom.add")
            .focused($rowFocus, equals: .addCustomRow)
            .id(RowFocus.addCustomRow)
        } else {
            link
        }
        #else
        link
        #endif
    }

    var body: some View {
        let options = includesRecommendations ? layout.recommendations(accountID: accountID) : HomeRecommendationOptions()
        let externalRows = layout.externalRows(accountID: accountID)
        let managesExternalRows = externalRowsFeature?.kinds.isEmpty == false || !externalRows.isEmpty
        let configuredRows = rows.filter { !$0.id.hasPrefix(ExternalChart.homeRowPrefix + "custom:") }
        let allRows = configuredRows + externalRows.map { Row(id: $0.chart.homeRowID, title: $0.title) } + options.rowIDs.enumerated().map { index, id in
            Row(id: id, title: "Recommendation Row \(index + 1)")
        }
        let defaults = allRows.map(\.id)
        let availability = liveTVAvailability
        let availableImageRows = imageTypeRows.filter { row in
            switch row.id {
            case HomeLayout.onNow: availability == .airing
            case HomeLayout.liveTV: availability.hasLineup
            default: true
            }
        }
        let order = layout.rows(defaults: defaults, accountID: accountID, moonbaseOrderEndpoint: moonbaseOrderEndpoint)
            .filter { availability.hasLineup || ($0 != HomeLayout.liveTV && $0 != HomeLayout.onNow) }
        let orderedRows = order.compactMap { id in allRows.first { $0.id == id } }.filter { row in
            guard usesTVJellyfinRows else { return true }
            if row.id == HomeLayout.studios { return layout.displaysStudioRow(accountID: accountID) }
            if disabledRowGroup(row.id) == .favorites { return layout.displaysFavoriteRows(accountID: accountID) }
            return true
        }
        let enabled = orderedRows.filter { layout.isEnabled(row: $0.id, accountID: accountID) }
        let disabled = usesTVJellyfinRows ? Dictionary(grouping: orderedRows.filter {
            !layout.isEnabled(row: $0.id, accountID: accountID)
        }) { disabledRowGroup($0.id) } : [:]
        let customIDs = Set(layout.customRows(accountID: accountID).map(\.id))
        NavigationStack {
            let editor = List {
                if usesTVJellyfinRows {
                    groupedRows(enabled: enabled, disabled: disabled, defaults: defaults,
                                customIDs: customIDs, availability: availability)
                    if includesLibraryListDiscovery {
                        Section {
                            Toggle("Display Favorites Rows", isOn: Binding(
                                get: { layout.displaysFavoriteRows(accountID: accountID) },
                                set: { displayed in
                                    update { $0.setDisplaysFavoriteRows(displayed, accountID: accountID) }
                                    #if os(tvOS)
                                    visibilityFocusTarget = .favoriteRowsDisplay
                                    #endif
                                }
                            ))
                            .accessibilityIdentifier("home.favorites.display")
                            #if os(tvOS)
                            .focused($rowFocus, equals: .favoriteRowsDisplay)
                            .id(RowFocus.favoriteRowsDisplay)
                            #endif
                            #if os(tvOS)
                            if layout.displaysFavoriteRows(accountID: accountID) {
                                let options = layout.favoriteRowOptions(accountID: accountID)
                                libraryListSortLink(.favoriteField, value: options.sort.title)
                                libraryListSortLink(.favoriteDirection, value: options.descending
                                    ? String(localized: "Descending") : String(localized: "Ascending"))
                            }
                            #endif
                            Toggle("Display Collections Rows", isOn: Binding(
                                get: { layout.discoversCollectionRows(accountID: accountID) },
                                set: { enabled in
                                    update { $0.setDiscoversCollectionRows(enabled, accountID: accountID) }
                                    #if os(tvOS)
                                    visibilityFocusTarget = .collectionDiscovery
                                    #endif
                                }
                            ))
                            .accessibilityIdentifier("home.collections.discovery")
                            #if os(tvOS)
                            .focused($rowFocus, equals: .collectionDiscovery)
                            .id(RowFocus.collectionDiscovery)
                            #endif
                            if layout.discoversCollectionRows(accountID: accountID) ||
                                layout.isEnabled(row: HomeSupplement.collections.id, accountID: accountID) {
                                libraryListSortingControls(.collection)
                            }
                            if layout.discoversCollectionRows(accountID: accountID) {
                                libraryListEpisodeControl(.collection)
                            }
                            Toggle("Display Playlists Rows", isOn: Binding(
                                get: { layout.discoversPlaylistRows(accountID: accountID) },
                                set: { enabled in
                                    update { $0.setDiscoversPlaylistRows(enabled, accountID: accountID) }
                                    #if os(tvOS)
                                    visibilityFocusTarget = .playlistDiscovery
                                    #endif
                                }
                            ))
                            .accessibilityIdentifier("home.playlists.discovery")
                            #if os(tvOS)
                            .focused($rowFocus, equals: .playlistDiscovery)
                            .id(RowFocus.playlistDiscovery)
                            #endif
                            if layout.discoversPlaylistRows(accountID: accountID) ||
                                layout.isEnabled(row: HomeSupplement.playlists.id, accountID: accountID) {
                                libraryListSortingControls(.playlist)
                            }
                            if layout.discoversPlaylistRows(accountID: accountID) {
                                libraryListEpisodeControl(.playlist)
                            }
                            Toggle("Display Genres Rows", isOn: Binding(
                                get: { layout.discoversGenreRows(accountID: accountID) },
                                set: { enabled in
                                    update { $0.setDiscoversGenreRows(enabled, accountID: accountID) }
                                    #if os(tvOS)
                                    visibilityFocusTarget = .genreDiscovery
                                    #endif
                                }
                            ))
                            .accessibilityIdentifier("home.genres.discovery")
                            #if os(tvOS)
                            .focused($rowFocus, equals: .genreDiscovery)
                            .id(RowFocus.genreDiscovery)
                            #endif
                            #if os(tvOS)
                            if layout.discoversGenreRows(accountID: accountID) {
                                let options = layout.genreOptions(accountID: accountID)
                                libraryListSortLink(.genreField, value: options.rowSort.title)
                                libraryListSortLink(.genreDirection, value: options.descending
                                    ? String(localized: "Descending") : String(localized: "Ascending"))
                            }
                            #endif
                        }
                    }
                }
                if includesActivityMerge || includesActivityAction {
                    Section {
                        if includesActivityMerge {
                            Toggle("Merge Continue Watching and Next Up", isOn: Binding {
                                layout.mergesContinueWatchingAndNextUp(accountID: accountID)
                            } set: { enabled in
                                update { $0.setMergesContinueWatchingAndNextUp(enabled, accountID: accountID) }
                            })
                            .accessibilityIdentifier("home.activity.merge")
                            if let context = activityGroupingSyncContext, let accounts = homeSettingsAccounts {
                                NavigationLink {
                                    HomeActivityGroupingSyncView(accounts: accounts, context: context,
                                                                 profileRevision: accounts.activeProfileRevision)
                                } label: {
                                    Label("Activity Grouping Sync", systemImage: "arrow.triangle.2.circlepath")
                                }
                                .accessibilityIdentifier("home.activity.sync.open")
                            }
                        }
                        if includesActivityAction {
                            Picker("Default Action", selection: Binding {
                                layout.activityDefaultAction(accountID: accountID)
                            } set: { action in
                                update { $0.setActivityDefaultAction(action, accountID: accountID) }
                            }) {
                                ForEach(HomeActivityDefaultAction.allCases, id: \.self) { action in
                                    Text(action.title).tag(action)
                                }
                            }
                            .accessibilityIdentifier("home.activity.default-action")
                        }
                        if supportsNextUpWindow {
                            Picker("Max days in Next Up", selection: Binding {
                                layout.nextUpWindow(accountID: accountID)
                            } set: { window in
                                update { $0.setNextUpWindow(window, accountID: accountID) }
                            }) {
                                ForEach(HomeNextUpWindow.allCases, id: \.self) { window in
                                    if window == .unlimited {
                                        Text("No limit").tag(window)
                                    } else {
                                        Text(nextUpDuration(days: window.rawValue)).tag(window)
                                    }
                                }
                            }
                            .accessibilityIdentifier("home.activity.next-up-cutoff")
                        }
                    }
                }
                if customCatalog?.server != nil {
                    Section("Genre Shelf") {
                        Picker("Media", selection: genreBinding(\.scope)) {
                            Text("Movies and TV Shows").tag(GenreScope.moviesAndShows)
                            Text("Movies").tag(GenreScope.movies)
                            Text("TV Shows").tag(GenreScope.shows)
                        }
                        if !usesTVJellyfinRows {
                            Toggle("Descending Order", isOn: genreBinding(\.descending))
                        }
                    }
                }
                if let server = customCatalog?.server {
                    studioSettingsSection(server)
                }
                if includesLatestOptions {
                    Section("Recent Shelves") {
                        if let server = customCatalog?.server, let accounts = homeSettingsAccounts,
                           let onSaved = onLatestSettingsSaved, LatestLibraryVisibilityClient.supports(server.session.kind),
                           accounts.active == server.session {
                            NavigationLink {
                                LatestLibraryVisibilityView(client: .init(server: server), accounts: accounts, onSaved: onSaved)
                            } label: {
                                Label("Libraries in Recent Shelves", systemImage: "rectangle.stack")
                            }
                            .accessibilityIdentifier("home.recent-libraries.settings")
                        }
                        Toggle("Group by Media Type", isOn: latestBinding(\.groupByType))
                            .accessibilityIdentifier("home.federated-latest.group")
                        Toggle("Hide Watched", isOn: latestBinding(\.hidesWatched))
                            .accessibilityIdentifier("home.federated-latest.hide-watched")
                        Picker("TV Releases", selection: recentlyReleasedSeriesType) {
                            ForEach(RecentlyReleasedSeriesType.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("home.recently-released.series-type")
                    }
                }
                if includesSeasonalOptions || layout.syncsSeasonalPreferences(accountID: accountID) {
                    Section {
                        NavigationLink {
                            SeasonalHomeSettingsView(accountID: accountID, allowsSync: allowsSeasonalSync, retrySync: retrySeasonalSync)
                        } label: {
                            Label("Seasonal Row", systemImage: "calendar")
                        }
                        .accessibilityIdentifier("home.seasonal.settings")
                    }
                }
                if managesExternalRows || externalRowsFeature?.supportsBuiltinHomeOrder == true {
                    Section {
                        NavigationLink {
                            ExternalHomeRowsEditor(accountID: accountID, feature: externalRowsFeature, homeOrderDefaults: defaults,
                                                   managesExternalRows: managesExternalRows)
                        } label: {
                            Label(managesExternalRows ? "External Rows" : "Home Order Sync", systemImage: "list.bullet.rectangle")
                        }
                        .accessibilityIdentifier(managesExternalRows ? "home.external-rows.manage" : "home.layout-order.manage")
                    }
                }
                if !availableImageRows.isEmpty {
                    Section {
                        NavigationLink {
                            HomeRowImageTypesView(rows: availableImageRows, accountID: accountID,
                                                  allowsSync: allowsRowImageSync, retrySync: retryRowImageSync)
                        } label: {
                            Label("Image Type per Row", systemImage: "photo.on.rectangle")
                        }
                        .accessibilityIdentifier("home.imageTypes")
                    }
                }
                if !usesTVJellyfinRows {
                    Section("Rows") {
                        ForEach(orderedRows) { row in
                            VStack(alignment: .leading) {
                                rowVisibility(row, availability: availability) { enabled in
                                    setShelfVisibility(enabled, row: row.id)
                                }
                                HStack {
                                    rowMoveButtons(row.id, order: order, defaults: defaults)
                                    if customIDs.contains(row.id) { removeRow(row.id) }
                                }
                                #if os(iOS)
                                .buttonStyle(.borderless)
                                .labelStyle(.iconOnly)
                                #endif
                            }
                        }
                    }
                }
                if let customCatalog, let server = customCatalog.server {
                    Section {
                        addCustomRowControl(catalog: customCatalog, server: server)
                    }
                }
                if includesRecommendations {
                    recommendations(options)
                }
                if includesReleaseOptions { releaseOptions }
                Section {
                    Button("Restore Default Home", systemImage: "arrow.counterclockwise") {
                        update { $0.reset(accountID: accountID, nextUpDefault: supportsNextUpWindow ? .days365 : nil) }
                    }
                }
            }
            .navigationTitle("Edit Home")
            #if os(tvOS)
            .navigationDestination(isPresented: $showsCustomRowPicker) {
                if let customCatalog, let server = customCatalog.server {
                    HomeCustomRowPicker(catalog: customCatalog, server: server, accountID: accountID)
                }
            }
            .onChange(of: showsCustomRowPicker) { wasPresented, presented in
                if wasPresented && !presented { visibilityFocusTarget = .addCustomRow }
            }
            .navigationDestination(isPresented: $showsStudioSettings) {
                if let server = customCatalog?.server, layout.displaysStudioRow(accountID: accountID) {
                    HomeStudioSettingsView(server: server, accountID: accountID)
                }
            }
            .onChange(of: showsStudioSettings) { wasPresented, presented in
                if wasPresented && !presented { visibilityFocusTarget = .studioSettings }
            }
            .navigationDestination(item: $libraryListSortRoute) { route in
                libraryListSortOptions(route)
            }
            .onChange(of: libraryListSortRoute) { previous, current in
                if current == nil, let previous { visibilityFocusTarget = .libraryListSort(previous) }
            }
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            preferFirstRowFocus(editor, enabled: enabled.map(\.id), firstGroup: DisabledRowGroup.allCases.first { disabled[$0] != nil })
        }
        .task(id: liveTVSettingsScope) { await checkLiveTVAvailability(liveTVSettingsScope) }
    }

    @ViewBuilder
    private func studioSettingsSection(_ server: MediaServer) -> some View {
        #if os(tvOS)
        if usesTVJellyfinRows {
            Section {
                Toggle("Display Studio Row", isOn: Binding {
                    layout.displaysStudioRow(accountID: accountID)
                } set: { displayed in
                    update { $0.setDisplaysStudioRow(displayed, accountID: accountID) }
                    visibilityFocusTarget = .studioDisplay
                })
                .accessibilityIdentifier("home.studios.display")
                .focused($rowFocus, equals: .studioDisplay)
                .id(RowFocus.studioDisplay)
                if layout.displaysStudioRow(accountID: accountID) {
                    Button {
                        showsStudioSettings = true
                    } label: {
                        Label("Studio Shelf", systemImage: "building.2")
                    }
                    .accessibilityIdentifier("home.studios.settings")
                    .focused($rowFocus, equals: .studioSettings)
                    .id(RowFocus.studioSettings)
                }
            }
        } else {
            studioSettingsLink(server)
        }
        #else
        studioSettingsLink(server)
        #endif
    }

    private func studioSettingsLink(_ server: MediaServer) -> some View {
        Section {
            NavigationLink {
                HomeStudioSettingsView(server: server, accountID: accountID)
            } label: {
                Label("Studio Shelf", systemImage: "building.2")
            }
            .accessibilityIdentifier("home.studios.settings")
        }
    }

    private var canEditUpcomingMerge: Bool {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone, let session = customCatalog?.server?.session,
           session.kind == .jellyfin, session.accountID == accountID {
            return layout.canMergeUpcomingReleases(accountID: accountID)
        }
        #endif
        return true
    }

    private var releaseOptions: some View {
        Section("Upcoming Releases") {
            let merge = releaseBinding(\.merge)
            Toggle("Merge Movie and TV Releases", isOn: Binding(
                get: { canEditUpcomingMerge && merge.wrappedValue },
                set: { if canEditUpcomingMerge { merge.wrappedValue = $0 } }
            ))
            .disabled(!canEditUpcomingMerge)
            .accessibilityIdentifier("home.calendar.merge")
            if includesCalendarSeeAllCard {
                Toggle("See All card", isOn: releaseBinding(\.showsSeeAllCard))
            }
            Toggle("Hide Downloaded Movies", isOn: releaseBinding(\.hideDownloadedMovies))
            Toggle("Hide Downloaded Episodes", isOn: releaseBinding(\.hideDownloadedShows))
            Toggle("Show Movie Release Dates", isOn: releaseBinding(\.showMovieDates))
            Toggle("Show Episode Air Dates", isOn: releaseBinding(\.showEpisodeDates))
            Toggle("Show Episode Numbers", isOn: releaseBinding(\.showEpisodeNumbers))
            ForEach([ReleaseCalendarEntry.Release.cinema, .digital, .physical]) { release in
                let releases = releaseBinding(\.releases)
                Toggle(release.title, isOn: Binding(get: { releases.wrappedValue.contains(release) }, set: { enabled in
                    var values = releases.wrappedValue
                    if enabled { values.insert(release) } else { values.remove(release) }
                    releases.wrappedValue = values
                }))
            }
        }
    }

    @ViewBuilder
    private func libraryListSortingControls(_ kind: LibraryListKind) -> some View {
        #if os(tvOS)
        let options = libraryListOptions(kind)
        libraryListSortLink(.field(kind), value: options.sort.title)
        libraryListSortLink(.direction(kind), value: options.descending ? String(localized: "Descending") : String(localized: "Ascending"))
        #endif
    }

    @ViewBuilder
    private func libraryListEpisodeControl(_ kind: LibraryListKind) -> some View {
        #if os(tvOS)
        let focus = RowFocus.libraryListEpisodes(kind)
        Toggle("Show Individual Episodes", isOn: Binding(
            get: {
                switch kind {
                case .collection: layout.showsDiscoveredCollectionEpisodes(accountID: accountID)
                case .playlist: layout.showsDiscoveredPlaylistEpisodes(accountID: accountID)
                }
            },
            set: { enabled in
                update { layout in
                    switch kind {
                    case .collection: layout.setShowsDiscoveredCollectionEpisodes(enabled, accountID: accountID)
                    case .playlist: layout.setShowsDiscoveredPlaylistEpisodes(enabled, accountID: accountID)
                    }
                }
                visibilityFocusTarget = focus
            }
        ))
        .accessibilityIdentifier(kind == .playlist ? "home.playlists.show-episodes" : "home.collections.show-episodes")
        .focused($rowFocus, equals: focus)
        .id(focus)
        #endif
    }

    #if os(tvOS)
    private func libraryListOptions(_ kind: LibraryListKind) -> HomeLibraryListRowOptions {
        kind == .playlist ? layout.playlistRowOptions(accountID: accountID) : layout.collectionRowOptions(accountID: accountID)
    }

    private func libraryListSortLink(_ route: LibraryListSortRoute, value: String) -> some View {
        Button {
            libraryListSortRoute = route
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(route.title)
                    Text(value).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier(route.identifier)
        .focused($rowFocus, equals: .libraryListSort(route))
        .id(RowFocus.libraryListSort(route))
    }

    private func libraryListSortOptions(_ route: LibraryListSortRoute) -> some View {
        List {
            switch route {
            case .field(let kind):
                let options = libraryListOptions(kind)
                ForEach(HomeLibraryListRowOptions.Sort.allCases) { sort in
                    libraryListSortChoice(sort.title, selected: options.sort == sort) {
                        updateLibraryListRowOption(kind, \.sort, value: sort)
                    }
                }
            case .direction(let kind):
                libraryListSortDirections(descending: libraryListOptions(kind).descending) { descending in
                    updateLibraryListRowOption(kind, \.descending, value: descending)
                }
            case .favoriteField:
                let options = layout.favoriteRowOptions(accountID: accountID)
                ForEach(HomeStudioShelf.Sort.allCases) { sort in
                    libraryListSortChoice(sort.title, selected: options.sort == sort) {
                        updateFavoriteRowOption(\.sort, value: sort)
                    }
                }
            case .favoriteDirection:
                libraryListSortDirections(descending: layout.favoriteRowOptions(accountID: accountID).descending) { descending in
                    updateFavoriteRowOption(\.descending, value: descending)
                }
            case .genreField:
                let options = layout.genreOptions(accountID: accountID)
                ForEach(HomeStudioShelf.Sort.allCases) { sort in
                    libraryListSortChoice(sort.title, selected: options.rowSort == sort) {
                        genreBinding(\.sort).wrappedValue = sort == .name ? nil : sort
                        libraryListSortRoute = nil
                    }
                }
            case .genreDirection:
                libraryListSortDirections(descending: layout.genreOptions(accountID: accountID).descending) { descending in
                    genreBinding(\.descending).wrappedValue = descending
                    libraryListSortRoute = nil
                }
            }
        }
        .navigationTitle(route.title)
    }

    @ViewBuilder
    private func libraryListSortDirections(descending: Bool, select: @escaping (Bool) -> Void) -> some View {
        libraryListSortChoice(String(localized: "Ascending"), selected: !descending) { select(false) }
        libraryListSortChoice(String(localized: "Descending"), selected: descending) { select(true) }
    }

    private func libraryListSortChoice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func updateFavoriteRowOption<Value>(_ keyPath: WritableKeyPath<HomeFavoriteRowOptions, Value>, value: Value) {
        update { layout in
            var options = layout.favoriteRowOptions(accountID: accountID)
            options[keyPath: keyPath] = value
            layout.setFavoriteRowOptions(options, accountID: accountID)
        }
        libraryListSortRoute = nil
    }

    private func updateLibraryListRowOption<Value>(_ kind: LibraryListKind, _ keyPath: WritableKeyPath<HomeLibraryListRowOptions, Value>,
                                                   value: Value) {
        var options = libraryListOptions(kind)
        options[keyPath: keyPath] = value
        update { layout in
            switch kind {
            case .collection: layout.setCollectionRowOptions(options, accountID: accountID)
            case .playlist: layout.setPlaylistRowOptions(options, accountID: accountID)
            }
        }
        libraryListSortRoute = nil
    }
    #endif

    private func genreBinding<Value>(_ keyPath: WritableKeyPath<FederatedHomeGenres.Options, Value>) -> Binding<Value> {
        Binding(get: { layout.genreOptions(accountID: accountID)[keyPath: keyPath] }, set: { value in
            update { layout in
                var options = layout.genreOptions(accountID: accountID)
                options[keyPath: keyPath] = value
                layout.setGenreOptions(options, accountID: accountID)
            }
        })
    }

    private var recentlyReleasedSeriesType: Binding<RecentlyReleasedSeriesType> {
        Binding(get: { layout.recentlyReleasedSeriesType(accountID: accountID) }, set: { type in
            update { $0.setRecentlyReleasedSeriesType(type, accountID: accountID) }
        })
    }

    private func latestBinding(_ keyPath: WritableKeyPath<FederatedHomeLatest.Options, Bool>) -> Binding<Bool> {
        Binding(get: { layout.latestOptions(accountID: accountID)[keyPath: keyPath] }, set: { value in
            update { layout in
                var latest = layout.latestOptions(accountID: accountID)
                latest[keyPath: keyPath] = value
                layout.setLatestOptions(latest, accountID: accountID)
            }
        })
    }

    private func releaseBinding<Value>(_ keyPath: WritableKeyPath<HomeReleaseCalendarOptions, Value>) -> Binding<Value> {
        Binding(get: { layout.releaseCalendar(accountID: accountID)[keyPath: keyPath] }, set: { value in
            update { layout in
                var options = layout.releaseCalendar(accountID: accountID)
                options[keyPath: keyPath] = value
                layout.setReleaseCalendar(options, accountID: accountID)
            }
        })
    }

    @ViewBuilder private func recommendations(_ options: HomeRecommendationOptions) -> some View {
        Section("Rewatch") {
        Toggle("Include Movies", isOn: rewatchBinding(\.movies))
        Toggle("Include TV Shows", isOn: rewatchBinding(\.shows))
        Toggle("Include Collections", isOn: rewatchBinding(\.collections))
        Picker("Sort", selection: rewatchBinding(\.sort)) {
            ForEach(RewatchOptions.Sort.allCases) { Text($0.title).tag($0) }
        }
    }
    Section("Since You Watched") {
        Picker("Recommendation Rows", selection: recommendationBinding(\.rows)) {
            Text("Off").tag(0)
            ForEach(1...5, id: \.self) { count in Text(count.formatted()).tag(count) }
        }
        .accessibilityIdentifier("home.recommendations.count")
        if options.rows > 0 {
            Picker("Media", selection: recommendationBinding(\.scope)) {
                ForEach(HomeRecommendationOptions.Scope.allCases) { Text($0.title).tag($0) }
            }
            #if os(iOS)
            .accessibilityIdentifier("home.recommendations.media")
            #endif
            Picker("Based On", selection: recommendationBinding(\.seed)) {
                ForEach(HomeRecommendationOptions.Seed.allCases) { Text($0.title).tag($0) }
            }
            Picker("Recommendations From", selection: recommendationBinding(\.provider)) {
                ForEach(HomeRecommendationOptions.Provider.allCases) { Text($0.title).tag($0) }
            }
            #if os(iOS)
            .accessibilityIdentifier("home.recommendations.provider")
            #endif
            Toggle("Include Watched Titles", isOn: recommendationBinding(\.includeWatched))
            Toggle("Limit to Anchor’s Age Rating", isOn: recommendationBinding(\.limitRating))
        }
    }
    }

    private func rewatchBinding<Value>(_ key: WritableKeyPath<RewatchOptions, Value>) -> Binding<Value> {
        Binding {
            layout.rewatch(accountID: accountID)[keyPath: key]
        } set: { value in
            update { layout in
                var options = layout.rewatch(accountID: accountID)
                options[keyPath: key] = value
                layout.setRewatch(options, accountID: accountID)
            }
        }
    }

    private func recommendationBinding<Value>(_ key: WritableKeyPath<HomeRecommendationOptions, Value>) -> Binding<Value> {
        Binding {
            layout.recommendations(accountID: accountID)[keyPath: key]
        } set: { value in
            update { layout in
                var options = layout.recommendations(accountID: accountID)
                options[keyPath: key] = value
                layout.setRecommendations(options, accountID: accountID)
            }
        }
    }

    private func nextUpDuration(days: Int) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day]
        formatter.unitsStyle = .full
        return formatter.string(from: DateComponents(day: days)) ?? String(localized: "\(days) days")
    }

    private func setShelfVisibility(_ enabled: Bool, row: String) {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone, let session = customCatalog?.server?.session,
           session.kind == .jellyfin, homeSettingsAccounts?.active == session,
           MoonbaseHomeOrderBuiltin.allCases.contains(where: { $0.supportsVisibilityImport && $0.homeRowID == row }) {
            update { $0.editShelfVisibility(enabled, row: row, accountID: accountID) }
            return
        }
        #endif
        update { $0.setEnabled(enabled, row: row, accountID: accountID) }
    }

    private func update(_ edit: (inout HomeLayout) -> Void) {
        var updated = HomeLayout(data: layoutData)
        edit(&updated)
        layoutData = updated.data
    }
}
