import SwiftUI

struct MediaDetailView: View {
    let catalog: CatalogModel
    let item: MediaItem
    let play: (MediaItem) -> Void
    let open: (MediaItem) -> Void
    var download: ((MediaItem, OfflineDownloadQuality) -> Void)? = nil
    var playContainer: ((ContainerPlaybackPlan) -> Void)? = nil
    var syncPlay: SyncPlayCoordinator? = nil
    var trailerContext: MoonbaseFeatureContext? = nil
    var playFromChapter: ((MediaItem, Int64) -> Void)? = nil
    #if os(iOS)
    var originalResumeTicks: ((MediaItem) -> Int64?)? = nil
    var playDownloadedOriginal: ((MediaItem, @escaping () -> Bool) -> Void)? = nil
    var playFromServer: ((MediaItem) -> Void)? = nil
    #endif
    #if os(iOS) || os(tvOS)
    var playEpisodeFromDetailsMenu: ((NativeMediaBarActivation.Intent) async -> Bool)? = nil
    #endif
    #if os(tvOS)
    var playEpisodeFromCard: ((MediaItem) -> Bool)? = nil
    #endif

    @Environment(\.libraryGenreCollectionScope) private var libraryGenreCollectionScope
    @Environment(\.permitsEpisodeCardSeriesNavigation) private var permitsEpisodeCardSeriesNavigation
    @Environment(\.catalogOpenFullDetails) private var openFullDetails

    @State private var fetched: MediaItem?
    @State private var children: [MediaItem] = []
    @State private var related: [MediaItem] = []
    @State private var extras: [MediaItem] = []
    @State private var trailers: [MediaItem] = []
    @State private var checkedTrailersFor: String?
    @State private var discoveredTrailer: (TrailerLookup, TrailerChoice)?
    @State private var loadedReviews: (lookup: ReviewLookup, reviews: [TitleReview])?
    @AppStorage(JellyfinDetailSections.Preferences.storageKey) private var detailSectionsData = Data()
    #if os(iOS)
    @AppStorage(SeerrDiscoveryPreferences.storageKey) private var seerrContentData = Data()
    @State private var loadedMissingBoxSetMovies: (lookup: MissingBoxSetLookup, source: JellyfinBoxSetSeerrMovies?)?
    @State private var loadedLocalIssue: (lookup: LocalIssueLookup, source: JellyfinLocalSeerrIssueSource?)?
    @State private var localIssuePresentation: LocalIssuePresentation?
    @State private var reportedLocalIssue: LocalIssueLookup?
    @State private var verifiedDetailTitle: (viewer: JellyfinDetailSections.Viewer, item: MediaItem)?
    @State private var loadedParentCollections: (lookup: ParentCollectionsLookup, shelves: [JellyfinParentCollections.Shelf])?
    #endif
    @State private var mediaSourceID: String?
    @State private var trackSelection = PlaybackTrackSelection()
    @State private var message: String?
    @State private var loadingChildren = false
    #if os(iOS) || os(tvOS)
    @State private var personFilmography: (scope: PersonFilmographyScope, person: MediaItem, snapshot: JellyfinPersonFilmography)?
    @State private var failedPersonFilmography: PersonFilmographyScope?
    @State private var retryPersonFilmography = 0
    @State private var personCreditType = JellyfinPersonFilmography.Category.movies
    @AppStorage(PersonFilmographySortPreferences.storageKey) private var personCreditSortData = Data()
    #endif
    #if os(iOS)
    @State private var personSortSyncPresentation: PersonSortSyncPresentation?
    #endif
    #if os(tvOS)
    @State private var tvPersonOpenedScope: PersonFilmographyScope?
    @State private var tvReturningPersonCredit: TVPersonCreditReturn?
    @State private var tvPersonSortImport: TVPersonSortImport?
    @State private var tvPersonSortNotice: (scope: PersonFilmographyScope, message: LocalizedStringResource)?
    @FocusState private var tvPersonFocus: TVPersonFocus?
    #endif
    @State private var updating = false
    @State private var choosingDownloadQuality = false
    @State private var addingToList: LibraryListKind?
    @State private var editingList: LibraryListEditingDestination?
    #if os(iOS) || os(tvOS)
    @State private var renamingPlaylist: PlaylistRenameSelection?
    @State private var approvedPlaylistRename: PlaylistEntryRemoval.Scope?
    #endif
    @State private var pendingPlaylistRemoval: PlaylistEntryRemoval?
    #if os(iOS)
    @State private var visiblePlaylistVisit: UUID?
    @State private var visibleOriginalVisit: UUID?
    @State private var episodeDownloadVisit: UUID?
    @State private var episodeDownloadPresentation: EpisodeDownloadPresentation?
    @State private var approvedPlaylistMove: PlaylistMovePreview?
    @State private var verifiedPlaylistBrowse: PlaylistBrowseSnapshot?
    @State private var checkedPlaylistBrowse: PlaylistMovePreview?
    @State private var playlistBrowseOptions = JellyfinPlaylistBrowseOptions()
    @State private var playlistBrowsePanel: JellyfinPlaylistViewSettings.Panel?
    #endif
    @State private var editingMetadata = false
    @State private var editingArtwork: ArtworkSelection?
    @State private var metadataAccountID: String?
    @State private var confirmedPlexArtwork: PlexArtworkScope?
    @State private var playbackPreparation: Task<Void, Never>?
    #if os(iOS) || os(tvOS)
    @State private var confirmedArtistShuffle: ArtistShuffleSelection?
    #endif
    @State private var episodeActivityTask: Task<Void, Never>?
    #if os(iOS) || os(tvOS)
    @State private var episodePlaylist: DetailEpisodeCardSelection?
    #endif
    @AppStorage(HomeVisibility.storageKey) private var hiddenHomeTitles = Data()
    @State private var showsMinimalistDetails = false
    @State private var titleSectionSelection = NativeTitleSectionSelection()
    @State private var spotlightSection: NativeTitleSection?
    @State private var spotlightDestination: MediaItem?
    @State private var spotlightChapter: TitleChapter?
    @State private var lastSpotlightCard: NativeTitleSection?
    @FocusState private var focusedSpotlightCard: NativeTitleSection?
    @State private var approvedPreplaySubtitleSearch: ApprovedPreplaySubtitleSearch?
    @AppStorage(JellyfinSeriesPrimarySubtitleChoices.storageKey) private var primarySeriesSubtitleChoices = Data()
    @AppStorage(JellyfinSeriesAudioChoices.storageKey) private var seriesAudioChoices = Data()
    @State private var explicitSeriesAudioScope: PreplaySubtitleScope?
    @State private var explicitMovieAudioScope: PreplaySubtitleScope?
    @State private var explicitPrimarySubtitleScope: PreplaySubtitleScope?
    #if os(iOS) || os(tvOS)
    @State private var alternateJellyfinChapters: AlternateJellyfinChapters?

    private struct AlternateJellyfinChapters {
        let scope: PreplaySubtitleScope
        let chapters: [TitleChapter]
    }
    #endif

    private struct ApprovedPreplaySubtitleSearch {
        let scope: PreplaySubtitleScope
        let primaryLanguage: String?
    }

    private struct PreplaySubtitleScope: Equatable {
        let session: ServerSession
        let profileRevision: UUID
        let itemID: String
        let sourceID: String

        var client: RemoteSubtitleDownloadClient {
            RemoteSubtitleDownloadClient(server: MediaServer(session: session), itemID: sourceID, sourceID: sourceID,
                                         jellyfinEditionParentID: itemID)
        }
    }

    #if os(tvOS)
    @Environment(\.opensJellyfinTVTitleLink) private var opensJellyfinTVTitleLink
    @Environment(\.tvPlaybackIsPresented) private var tvPlaybackIsPresented
    @State private var episodePlaylistReturn: DetailEpisodeCardSelection?
    @State private var episodePlaybackReturn: DetailEpisodeCardSelection?
    @State private var episodeSeriesReturn: DetailEpisodeCardSelection?
    @State private var episodeShelfReturnFocus: String?
    @FocusState private var spotlightEpisodeFocus: String?

    private enum TVPlaybackAction: Hashable {
        case primary, shuffle, playlistOrder, moreActions
        case playlistRow(index: Int, mediaID: String, entryID: String?)
    }
    @FocusState private var tvPlaybackActionFocus: TVPlaybackAction?
    @State private var tvHomePlaybackPresented = false
    @State private var tvAlternateChapterPlayback: PreplaySubtitleScope?
    @State private var lastTVContainerPlaybackAction: TVPlaybackAction? = .primary
    @State private var tvStandaloneSongScope: ContainerPlaybackPlan.MusicBrowsingScope?
    @State private var collectionOffersResume = false
    @State private var showsCollectionPlaylist = false
    @State private var collectionPlaylistSort: JellyfinCollectionPlaylistSort = .automatic
    @State private var collectionPlaylistLaunch: TVCollectionPlaylistLaunch?
    @State private var collectionPlaylistReturnRow: String?

    private struct TVCollectionPlaylistLaunch {
        let collectionID: String
        let profileRevision: UUID
        let plan: ContainerPlaybackPlan
    }
    #endif
    @AppStorage("resumePlayback") private var resumePlayback = true
    @AppStorage(TrailerPlaybackPreferences.storageKey) private var trailerPreferencesData = Data()
    @AppStorage(NativeDetailStylePreferences.storageKey) private var detailStyleData = Data()
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(\.homePlaybackIntent) private var homePlaybackIntent
    @Environment(\.quickLookActions) private var quickLookActions
    @Environment(Accounts.self) private var accounts: Accounts?
    #if os(iOS)
    @Environment(DownloadLibrary.self) private var downloads
    #endif

    private struct TrailerLookup: Equatable {
        let itemID: String
        let context: MoonbaseFeatureContext
        let query: TitleTrailerFallback.Query
    }

    private struct ArtworkSelection: Identifiable, Sendable {
        let id = UUID()
        let itemID: String
        let itemType: String
        let session: ServerSession
        let profileRevision: UUID
    }

    private struct PlexArtworkScope: Equatable {
        let session: ServerSession
        let itemID: String
        let itemType: String
        let profileRevision: UUID
    }

    private var current: MediaItem {
        #if os(iOS) || os(tvOS)
        if let scope = personFilmographyScope {
            let person = personFilmography.flatMap { $0.scope == scope ? $0.person : nil }
            return catalog.resolved(person ?? item)
        }
        #endif
        return catalog.resolved(fetched ?? item)
    }

    private var playlistRemovalScope: PlaylistEntryRemoval.Scope? {
        #if os(iOS)
        return editPlaylistRemovalScope
        #else
        return nil
        #endif
    }

    private var permitsUnfilteredPlaylistMoves: Bool {
        #if os(iOS)
        !usesPlaylistProjection
        #else
        true
        #endif
    }

    private enum LibraryListEditingDestination: Hashable, Identifiable {
        case edit, reorder

        var id: Self { self }
    }

    #if os(iOS)
    private struct PlaylistMovePreview: Equatable {
        let scope: PlaylistEntryRemoval.Scope
        let visit: UUID
        let order: [LibraryListsClient.PlaylistMembership]
    }

    private struct PlaylistBrowseSnapshot {
        let preview: PlaylistMovePreview
        let entries: [MediaItem]
    }

    private var playlistMovePreview: PlaylistMovePreview? {
        guard let visit = visiblePlaylistVisit, let scope = playlistRenameScope,
              accounts?.kidsMode.isEnabled == false, !children.isEmpty else { return nil }
        return .init(scope: scope, visit: visit, order: children.map(LibraryListsClient.PlaylistMembership.init))
    }

    private var currentPlaylistBrowse: PlaylistBrowseSnapshot? {
        guard let snapshot = verifiedPlaylistBrowse, snapshot.preview == playlistMovePreview else { return nil }
        return snapshot
    }

    private var usesPlaylistProjection: Bool { current.type == "Playlist" && !playlistBrowseOptions.isOriginalOrder }

    private var offersPlaylistDrag: Bool {
        guard !usesPlaylistProjection, let preview = currentPlaylistBrowse?.preview,
              approvedPlaylistMove == preview, children.count > 1 else { return false }
        return PlaylistEntryRemoval.uniqueEntryIDs(in: children).count == children.count
    }

    private var projectedPlaylistOrdinals: [Int] {
        guard let entries = currentPlaylistBrowse?.entries else { return [] }
        return playlistBrowseOptions.displayedOrdinals(in: entries)
    }

    private var playableProjectedCount: Int {
        guard let entries = currentPlaylistBrowse?.entries else { return 0 }
        return projectedPlaylistOrdinals.lazy.filter { self.isPlayableProjectedEntry(entries[$0]) }.count
    }
    #endif

    private var editPlaylistRemovalScope: PlaylistEntryRemoval.Scope? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard current.type == "Playlist", !kidsModePolicy.enabled,
              let session = catalog.server?.session, session.kind == .jellyfin,
              let accounts, accounts.active == session else { return nil }
        return .init(session: session, profileRevision: accounts.activeProfileRevision, playlistID: current.id)
    }

    #if os(iOS) || os(tvOS)
    private struct PlaylistRenameSelection: Identifiable {
        let id = UUID()
        let playlist: MediaItem
        let scope: PlaylistEntryRemoval.Scope
    }

    private var playlistRenameScope: PlaylistEntryRemoval.Scope? {
        guard current.id == item.id, kidsModePolicy.allows(.editLibrary) else { return nil }
        return editPlaylistRemovalScope
    }

    private func refreshPlaylistRenameAvailability() async {
        approvedPlaylistRename = nil
        guard let scope = playlistRenameScope, let server = catalog.server else { return }
        let client = LibraryListsClient(server: server)
        let allowed = await client.canRenameOwnedPrivatePlaylist(current) { playlistRenameScope == scope }
        guard !Task.isCancelled, playlistRenameScope == scope, allowed else { return }
        approvedPlaylistRename = scope
    }

    @ViewBuilder
    private func playlistRenameSheet(_ selection: PlaylistRenameSelection) -> some View {
        if let server = catalog.server, playlistRenameScope == selection.scope {
            RenamePrivatePlaylistView(client: LibraryListsClient(server: server), playlist: selection.playlist,
                                      isCurrent: {
                renamingPlaylist?.id == selection.id && playlistRenameScope == selection.scope
            }) { updated in
                fetched = updated
            }
        }
    }

    private func playlistRenameDismissed() {
        #if os(tvOS)
        if playlistRenameScope != nil { tvPlaybackActionFocus = .moreActions }
        #endif
        Task { await refreshPlaylistRenameAvailability() }
    }
    #endif

    private var studioItems: [MediaItem] {
        guard catalog.server != nil, !kidsModePolicy.enabled else { return [] }
        return TitleStudios.browseItems(from: current)
    }

    private var titleChapters: [TitleChapter] {
        guard !kidsModePolicy.enabled, kidsModePolicy.allows(.play), catalog.server != nil,
              playFromChapter != nil, current.id == item.id, current.type != "TvChannel", current.isPlayable else { return [] }
        #if os(iOS) || os(tvOS)
        if usesExactAlternateJellyfinChapters {
            guard let scope = alternateJellyfinChapterScope, alternateJellyfinChapters?.scope == scope else { return [] }
            return alternateJellyfinChapters?.chapters ?? []
        }
        #endif
        switch detailStyle {
        case .classic, .nouveau, .modern, .spotlight: return TitleChapter.list(from: current, sourceID: mediaSourceID)
        default: return []
        }
    }

    #if os(iOS) || os(tvOS)
    private var usesExactAlternateJellyfinChapters: Bool {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        #endif
        guard detailStyle == .nouveau, current.type == "Movie", catalog.server?.session.kind == .jellyfin,
              let mediaSourceID else { return false }
        return mediaSourceID.caseInsensitiveCompare(current.id) != .orderedSame
    }

    private var alternateJellyfinChapterScope: PreplaySubtitleScope? {
        guard usesExactAlternateJellyfinChapters, !kidsModePolicy.enabled, kidsModePolicy.allows(.play),
              current.id == item.id, playFromChapter != nil, let sourceID = mediaSourceID,
              let fetched, fetched.id == current.id,
              let sources = fetched.mediaSources,
              sources.filter({ $0.id.caseInsensitiveCompare(current.id) == .orderedSame }).count == 1,
              sources.filter({ $0.id.caseInsensitiveCompare(sourceID) == .orderedSame }).count == 1,
              let session = catalog.server?.session, let accounts, accounts.active == session else { return nil }
        return .init(session: session, profileRevision: accounts.activeProfileRevision,
                     itemID: current.id, sourceID: sourceID)
    }

    private func loadAlternateJellyfinChapters(_ scope: PreplaySubtitleScope?) async {
        guard !Task.isCancelled, alternateJellyfinChapterScope == scope else { return }
        alternateJellyfinChapters = nil
        guard let scope, let fetched,
              let edition = try? await TitleChapter.loadJellyfinChapterEdition(sourceID: scope.sourceID,
                                                                               server: MediaServer(session: scope.session)),
              !Task.isCancelled, alternateJellyfinChapterScope == scope else { return }
        let chapters = TitleChapter.verifiedJellyfinAlternateList(root: fetched, edition: edition, sourceID: scope.sourceID)
        alternateJellyfinChapters = .init(scope: scope, chapters: chapters)
    }
    #endif

    private var detailStyle: NativeDetailStyle {
        let accountID = catalog.server?.session.accountID ?? NativeDetailStylePreferences.demoAccountID
        let preferred = NativeDetailStylePreferences(data: detailStyleData).style(for: accountID)
        if quickLookActions != nil && preferred.opensQuickLook(for: current.type) { return .quickLook }
        return preferred.fullPage(for: current.type)
    }

    private var trailerLookup: TrailerLookup? {
        guard checkedTrailersFor == item.id, fetched?.id == item.id,
              let trailerContext, trailerContext.session == catalog.server?.session,
              let query = TitleTrailerFallback.Query(item: current, localTrailers: trailers,
                                                    allowsExternalLinks: kidsModePolicy.allows(.externalLinks)) else { return nil }
        return TrailerLookup(itemID: item.id, context: trailerContext, query: query)
    }

    private var linkedTrailers: [TrailerChoice] {
        guard kidsModePolicy.allows(.externalLinks) else { return [] }
        let choices = TrailerChoice.make(local: [], remote: current.remoteTrailers ?? [])
        if choices.isEmpty, let discoveredTrailer, discoveredTrailer.0 == trailerLookup {
            return [discoveredTrailer.1]
        }
        return choices
    }

    private var opensTrailersExternally: Bool {
        TrailerPlaybackPreferences(data: trailerPreferencesData).opensExternally(accountID: catalog.server?.session.accountID ?? "demo")
    }

    private var metadataSession: ServerSession? {
        guard let session = catalog.server?.session,
              TitleMetadataDraft.canEdit(kind: session.kind, itemType: current.type, kidsMode: kidsModePolicy.enabled) else { return nil }
        return session
    }

    private var canEditMetadata: Bool {
        metadataAccountID != nil && metadataAccountID == metadataSession?.accountID
    }

    private var plexArtworkScope: PlexArtworkScope? {
        guard let accounts, let session = catalog.server?.session, session.kind == .plex, accounts.active == session,
              !kidsModePolicy.enabled, TitleArtworkClient.supportsPlexArtwork(itemType: current.type) else { return nil }
        return PlexArtworkScope(session: session, itemID: current.id, itemType: current.type,
                                profileRevision: accounts.activeProfileRevision)
    }

    private var artworkSession: ServerSession? {
        if canEditMetadata { return metadataSession }
        guard let scope = plexArtworkScope, scope == confirmedPlexArtwork else { return nil }
        return scope.session
    }

    private struct ReviewLookup: Equatable {
        let session: ServerSession
        let query: TitleReviewQuery
        var verifiedRevision: UUID?
    }

    private var detailSectionsViewer: JellyfinDetailSections.Viewer? {
        guard ["Movie", "Series"].contains(item.type), current.id == item.id, current.type == item.type else { return nil }
        #if os(tvOS)
        guard quickLookActions == nil else { return nil }
        #endif
        return .init(accounts: accounts, session: catalog.server?.session, restricted: kidsModePolicy.enabled)
    }

    private var detailSectionsVisibility: JellyfinDetailSections.Visibility {
        guard let viewer = detailSectionsViewer else { return .all }
        return JellyfinDetailSections.Preferences(data: detailSectionsData).visibility(accountID: viewer.session.accountID)
    }

    #if os(iOS)
    private var ordinaryBoxSetViewer: JellyfinDetailSections.Viewer? {
        guard item.type == "BoxSet", current.id == item.id, current.type == item.type,
              libraryGenreCollectionScope == nil, quickLookActions == nil else { return nil }
        return .init(accounts: accounts, session: catalog.server?.session, restricted: kidsModePolicy.enabled)
    }

    private var localIssueViewer: JellyfinDetailSections.Viewer? {
        guard ["Movie", "Series", "Season", "Episode"].contains(item.type),
              current.id == item.id, current.type == item.type, quickLookActions == nil,
              kidsModePolicy.allows(.requests) else { return nil }
        return .init(accounts: accounts, session: catalog.server?.session, restricted: kidsModePolicy.enabled)
    }

    private var verifiedDetailViewer: JellyfinDetailSections.Viewer? {
        detailSectionsViewer ?? ordinaryBoxSetViewer ?? localIssueViewer
    }

    private struct LocalIssueLookup: Equatable {
        let viewer: JellyfinDetailSections.Viewer
        let itemID: String
        let itemType: String
        let seerrRevision: UUID?
    }

    private struct LocalIssuePresentation: Identifiable {
        let id = UUID()
        let lookup: LocalIssueLookup
        let source: JellyfinLocalSeerrIssueSource
    }

    private var localIssueLookup: LocalIssueLookup? {
        guard let viewer = localIssueViewer, let proof = verifiedDetailTitle, proof.viewer == viewer,
              proof.item.id == item.id, proof.item.type == item.type else { return nil }
        let scope = SeerrAccountScope(session: viewer.session, companion: nil)
        let account = SeerrAccountState.shared
        guard !account.blocks(scope) else { return nil }
        return .init(viewer: viewer, itemID: proof.item.id, itemType: proof.item.type,
                     seerrRevision: account.authorizationID(for: scope))
    }

    @ViewBuilder private var localSeerrWatchlistAction: some View {
        if let lookup = localIssueLookup, let proof = verifiedDetailTitle {
            JellyfinLocalSeerrWatchlistControl(viewer: lookup.viewer, item: proof.item, authorizationID: lookup.seerrRevision) {
                localIssueLookup == lookup
            }
        }
    }

    @ViewBuilder private var localSeerrRequestActions: some View {
        if let lookup = localIssueLookup, ["Movie", "Series"].contains(lookup.itemType), let proof = verifiedDetailTitle {
            JellyfinLocalSeerrRequestControl(access: .init(viewer: lookup.viewer, item: proof.item,
                                                            authorizationID: lookup.seerrRevision) {
                localIssueLookup == lookup
            })
        }
    }

    @ViewBuilder private var localIssueAction: some View {
        if let lookup = localIssueLookup, let loadedLocalIssue, loadedLocalIssue.lookup == lookup,
           let source = loadedLocalIssue.source, source.access.isCurrent({ localIssueLookup == lookup }) {
            Button("Report an Issue", systemImage: "exclamationmark.bubble") {
                guard source.access.isCurrent({ localIssueLookup == lookup }) else { return }
                localIssuePresentation = .init(lookup: lookup, source: source)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("detail.jellyfin.report-issue")
            if reportedLocalIssue == lookup {
                Label("Issue Reported", systemImage: "checkmark.circle")
                    .accessibilityIdentifier("detail.jellyfin.issue-reported")
            }
        }
    }

    private struct MissingBoxSetLookup: Equatable {
        let viewer: JellyfinDetailSections.Viewer
        let itemID: String
        let seerrRevision: UUID?
        let hidesAdultContent: Bool
    }

    private var missingBoxSetLookup: MissingBoxSetLookup? {
        guard let viewer = ordinaryBoxSetViewer, let proof = verifiedDetailTitle, proof.viewer == viewer,
              proof.item.id == item.id, proof.item.type == "BoxSet", kidsModePolicy.allows(.requests),
              JellyfinDetailSections.Preferences(data: detailSectionsData)
                .visibility(accountID: viewer.session.accountID).shows(.missingCollectionMovies) else { return nil }
        let scope = SeerrAccountScope(session: viewer.session, companion: nil)
        let localAccount = SeerrAccountState.shared
        guard !localAccount.blocks(scope) else { return nil }
        let hidesAdultContent = SeerrDiscoveryPreferences(data: seerrContentData)
            .hidesAdultContent(accountID: viewer.session.accountID)
        return .init(viewer: viewer, itemID: proof.item.id,
                     seerrRevision: localAccount.authorizationID(for: scope), hidesAdultContent: hidesAdultContent)
    }

    @ViewBuilder private var missingBoxSetMoviesShelf: some View {
        if let lookup = missingBoxSetLookup, let loadedMissingBoxSetMovies, loadedMissingBoxSetMovies.lookup == lookup,
           let source = loadedMissingBoxSetMovies.source {
            VStack(alignment: .leading, spacing: 12) {
                Text("Missing Collection Movies")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                ForEach(source.movies) { movie in
                    NavigationLink {
                        JellyfinBoxSetMissingMovieView(source: source, movie: movie,
                                                      isCurrent: { source.access.isCurrent { missingBoxSetLookup == lookup } })
                    } label: {
                        SeerrTitleRow(item: movie)
                    }
                    .accessibilityIdentifier("detail.boxset.missing-movie.\(movie.tmdbID)")
                }
            }
            .padding(.horizontal, CatalogLayout.inset)
        }
    }

    private struct ParentCollectionsLookup: Equatable {
        let viewer: JellyfinDetailSections.Viewer
        let itemID: String
        let itemType: String
    }

    private var parentCollectionsLookup: ParentCollectionsLookup? {
        guard JellyfinParentCollections.supports(detailStyle), detailSectionsVisibility.shows(.collections),
              let viewer = detailSectionsViewer, let verifiedDetailTitle, verifiedDetailTitle.viewer == viewer,
              verifiedDetailTitle.item.id == current.id, verifiedDetailTitle.item.type == current.type else { return nil }
        return .init(viewer: viewer, itemID: current.id, itemType: current.type)
    }

    private var parentCollectionShelves: [JellyfinParentCollections.Shelf] {
        guard let parentCollectionsLookup, loadedParentCollections?.lookup == parentCollectionsLookup else { return [] }
        return loadedParentCollections?.shelves ?? []
    }
    #endif

    private var parentCollectionCount: Int {
        #if os(iOS)
        parentCollectionShelves.count
        #else
        0
        #endif
    }

    @ViewBuilder private func parentCollectionsContent(open destination: @escaping (MediaItem) -> Void) -> some View {
        #if os(iOS)
        if let lookup = parentCollectionsLookup {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(parentCollectionShelves, id: \.collection.id) { shelf in
                    let items = [shelf.collection] + shelf.members
                    MediaShelf(catalog: catalog, shelf: .init(title: shelf.collection.name, items: items), open: { selected in
                        guard parentCollectionsLookup == lookup, parentCollectionShelves.contains(where: {
                            $0.collection.id == shelf.collection.id
                                && ($0.collection.id == selected.id || $0.members.contains { $0.id == selected.id && $0.type == selected.type })
                        }) else { return }
                        destination(selected)
                    })
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("detail.parent-collection.\(shelf.collection.id)")
                }
            }
        }
        #else
        EmptyView()
        #endif
    }

    private var visibleCredits: [MediaItem.Person] {
        detailSectionsVisibility.people(current.people ?? [])
    }

    private var peopleSectionLabel: Text? {
        let setting = detailSectionsVisibility
        if !setting.shows(.cast), setting.shows(.crew) { return Text("Directors and Writers") }
        if setting.shows(.cast), !setting.shows(.crew) { return Text("Cast") }
        return nil
    }

    private var visibleStudioItems: [MediaItem] {
        detailSectionsVisibility.shows(.studios) ? studioItems : []
    }

    private var visibleExtras: [MediaItem] {
        detailSectionsVisibility.shows(.extras) ? extras : []
    }

    private var visibleRelated: [MediaItem] {
        detailSectionsVisibility.shows(.moreLikeThis) ? related : []
    }

    private var reviewLookup: ReviewLookup? {
        guard !kidsModePolicy.enabled, let session = catalog.server?.session, session.kind != .plex else { return nil }
        let language = locale.identifier(.bcp47)
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone && session.kind == .jellyfin {
            guard detailSectionsVisibility.shows(.reviews), let viewer = detailSectionsViewer,
                  let verifiedDetailTitle, verifiedDetailTitle.viewer == viewer,
                  verifiedDetailTitle.item.id == current.id, verifiedDetailTitle.item.type == current.type,
                  let query = TitleReviewQuery(item: verifiedDetailTitle.item, language: language) else { return nil }
            return ReviewLookup(session: session, query: query, verifiedRevision: viewer.revision)
        }
        #endif
        guard let query = TitleReviewQuery(item: current, language: language) else { return nil }
        return ReviewLookup(session: session, query: query)
    }

    private var reviews: [TitleReview] {
        guard let reviewLookup, loadedReviews?.lookup == reviewLookup else { return [] }
        return loadedReviews?.reviews ?? []
    }

    var body: some View {
        #if os(iOS) || os(tvOS)
        let personLoad = PersonFilmographyLoad(itemID: item.id, scope: personFilmographyScope, retry: retryPersonFilmography)
        #endif
        let content = Group {
            if tvPersonAccountChanged {
                ContentUnavailableView("Library Unavailable", systemImage: "lock")
            } else if kidsModePolicy.allows(current) {
                detailScroll
            } else {
                ContentUnavailableView("Unavailable in Kids Mode", systemImage: "lock")
            }
        }
        .modifier(NativeThemeCanvas())
        .navigationTitle("Details")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #elseif os(tvOS)
        .task(id: tvPlaybackIsPresented) {
            if !tvPlaybackIsPresented, let selection = episodePlaybackReturn {
                episodePlaybackReturn = nil
                restoreEpisodeCardFocus(selection)
                return
            }
            if let chapterScope = tvAlternateChapterPlayback {
                if !tvPlaybackIsPresented { tvAlternateChapterPlayback = nil }
                if alternateJellyfinChapterScope == chapterScope {
                    tvPlaybackActionFocus = nil
                    return
                }
            }
            let restoresJellyfinHomeDetailsFocus = homePlaybackIntent?.restoresHomeDetailsFocus == true
                && catalog.server?.session.kind == .jellyfin
            if restoresJellyfinHomeDetailsFocus, tvPlaybackIsPresented {
                tvHomePlaybackPresented = true
            }
            let restoresHomePlaybackFocus = restoresJellyfinHomeDetailsFocus && !tvPlaybackIsPresented && tvHomePlaybackPresented
            guard opensJellyfinTVTitleLink || restoresTVContainerPlaybackFocus || restoresHomePlaybackFocus else { return }
            tvPlaybackActionFocus = nil
            guard !tvPlaybackIsPresented else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            if collectionPlaylistReturnRow != nil, containerPlaybackKind == .collection {
                tvPlaybackActionFocus = .playlistOrder
                await Task.yield()
                guard !Task.isCancelled else { return }
                showsCollectionPlaylist = true
            } else {
                tvPlaybackActionFocus = restoresTVContainerPlaybackFocus ? restoredTVPlaybackAction : .primary
            }
            if restoresHomePlaybackFocus { tvHomePlaybackPresented = false }
            if containerPlaybackKind == .collection, genreCollectionScope == nil {
                let offersResume = await catalog.jellyfinCollectionOffersResume(current, policy: kidsModePolicy)
                if !Task.isCancelled { collectionOffersResume = offersResume }
            }
        }
        .sheet(isPresented: $showsCollectionPlaylist, onDismiss: collectionPlaylistDismissed) {
            JellyfinCollectionPlaylistOrderView(catalog: catalog, collection: current, policy: kidsModePolicy,
                                               returningTo: collectionPlaylistReturnRow,
                                               playRow: playContainer != nil && kidsModePolicy.allows(.play)
                                                   ? prepareCollectionPlaylistRow : nil,
                                               sort: $collectionPlaylistSort)
        }
        .onChange(of: item.id) { clearCollectionPlaylistOrder() }
        .onChange(of: accounts?.activeProfileRevision) { clearCollectionPlaylistOrder() }
        #endif
        .task(id: preplaySubtitleScope) {
            guard !Task.isCancelled else { return }
            approvedPreplaySubtitleSearch = nil
            guard let scope = preplaySubtitleScope, let approval = try? await scope.client.approveJellyfinSearch(),
                  !Task.isCancelled, preplaySubtitleScope == scope else { return }
            approvedPreplaySubtitleSearch = .init(scope: scope, primaryLanguage: approval.primarySubtitleLanguage)
        }
        #if os(iOS) || os(tvOS)
        .task(id: alternateJellyfinChapterScope) { await loadAlternateJellyfinChapters(alternateJellyfinChapterScope) }
        #endif
        #if os(iOS) || os(tvOS)
        .task(id: personLoad) {
            guard !Task.isCancelled, personLoad.scope == personFilmographyScope else { return }
            if let scope = personLoad.scope {
                #if os(tvOS)
                tvPersonOpenedScope = scope
                #endif
                await loadPersonFilmography(scope)
            } else {
                personFilmography = nil
                failedPersonFilmography = nil
                if !tvPersonAccountChanged { await load() }
            }
        }
        #else
        .task(id: item.id) { await load() }
        #endif
        .onChange(of: item.id) { resetTrackSelection() }
        .onChange(of: premiereSourceDetails?.sourceID, initial: true) { _, sourceID in
            trackSelection.changeSource(to: sourceID)
            explicitPrimarySubtitleScope = nil
            explicitSeriesAudioScope = nil
            explicitMovieAudioScope = nil
        }
        .onChange(of: premiereSourceDetails?.plexPreplayCaptions) { resetTrackSelection() }
        .onChange(of: premiereSourceDetails?.plexPreplayAudio) { resetTrackSelection() }
        .onChange(of: detailStyle) {
            titleSectionSelection = NativeTitleSectionSelection()
            titleSectionSelection.update(visibleTitleSections)
        }
        .onChange(of: visibleTitleSections, initial: true) { titleSectionSelection.update(visibleTitleSections) }
        .task(id: trailerLookup) { await discoverTrailer(trailerLookup) }

        return content
        .task(id: metadataSession) {
            metadataAccountID = nil
            guard let session = metadataSession,
                  await ServerAdministrationClient(session: session).hasAccess(),
                  !Task.isCancelled, metadataSession == session else { return }
            metadataAccountID = session.accountID
        }
        .task(id: plexArtworkScope) {
            confirmedPlexArtwork = nil
            guard let scope = plexArtworkScope else { return }
            let client = ServerAdministrationClient(session: scope.session)
            guard await client.hasPlexArtworkAccess(isCurrent: { plexArtworkScope == scope }),
                  !Task.isCancelled, plexArtworkScope == scope else { return }
            confirmedPlexArtwork = scope
        }
        .task(id: reviewLookup) { [lookup = reviewLookup] in
            guard let lookup, reviewLookup == lookup else { return }
            loadedReviews = nil
            let client = TitleReviewClient(server: MediaServer(session: lookup.session))
            if lookup.verifiedRevision != nil {
                guard await client.supportsJellyfinReviews(), !Task.isCancelled, reviewLookup == lookup else { return }
            }
            let result = try? await client.reviews(lookup.query)
            if !Task.isCancelled, reviewLookup == lookup { loadedReviews = (lookup, result ?? []) }
        }
        #if os(iOS)
        .task(id: parentCollectionsLookup) { [lookup = parentCollectionsLookup] in
            guard !Task.isCancelled else { return }
            guard let lookup else {
                loadedParentCollections = nil
                return
            }
            guard parentCollectionsLookup == lookup, loadedParentCollections?.lookup != lookup else { return }
            let client = JellyfinParentCollections(server: MediaServer(session: lookup.viewer.session))
            let shelves = try? await client.shelves(for: lookup.itemID, type: lookup.itemType) { parentCollectionsLookup == lookup }
            guard !Task.isCancelled, parentCollectionsLookup == lookup, let shelves else { return }
            loadedParentCollections = (lookup, shelves)
        }
        .task(id: missingBoxSetLookup) { [lookup = missingBoxSetLookup] in
            guard !Task.isCancelled else { return }
            guard let lookup else {
                loadedMissingBoxSetMovies = nil
                return
            }
            guard lookup == missingBoxSetLookup, loadedMissingBoxSetMovies?.lookup != lookup,
                  let boxSet = verifiedDetailTitle?.item else { return }
            let client = MediaServer(session: lookup.viewer.session)
            let policy = SeerrDiscoverContentPolicy(hidesAdultContent: lookup.hidesAdultContent)
            let source = try? await JellyfinBoxSetSeerrMovies.load(server: client, boxSet: boxSet, policy: policy) {
                missingBoxSetLookup == lookup
            }
            guard !Task.isCancelled, missingBoxSetLookup == lookup else { return }
            loadedMissingBoxSetMovies = (lookup, source)
        }
        .task(id: localIssueLookup) { [lookup = localIssueLookup] in
            guard !Task.isCancelled else { return }
            guard let lookup else {
                loadedLocalIssue = nil
                return
            }
            guard localIssueLookup == lookup, loadedLocalIssue?.lookup != lookup,
                  let proof = verifiedDetailTitle?.item else { return }
            let server = MediaServer(session: lookup.viewer.session)
            let source = try? await JellyfinLocalSeerrIssueSource.load(item: proof, server: server) {
                localIssueLookup == lookup
            }
            guard !Task.isCancelled, localIssueLookup == lookup else { return }
            loadedLocalIssue = (lookup, source)
        }
        .sheet(item: $localIssuePresentation) { presentation in
            let source = presentation.source
            let scope = source.formScope { localIssueLookup == presentation.lookup }
            SeerrIssueReportView(client: source.access.client, title: source.title, mediaID: source.mediaID,
                                 kind: source.target.kind, scopedReport: scope) {
                guard scope.isCurrent() else { return }
                reportedLocalIssue = presentation.lookup
            }
        }
        #endif
        .sheet(item: $spotlightSection, onDismiss: spotlightDismissed) { section in
            NativeSpotlightSectionSheet(section: section, close: { spotlightSection = nil },
                                        content: spotlightContent(section), titleOverride: section == .cast ? peopleSectionLabel : nil)
                #if os(iOS) || os(tvOS)
                .sheet(item: episodePlaylistBinding(inSpotlight: true), onDismiss: episodePlaylistDismissed,
                       content: episodePlaylistPicker)
                #endif
        }
        #if os(iOS) || os(tvOS)
        .sheet(item: episodePlaylistBinding(inSpotlight: false), onDismiss: episodePlaylistDismissed,
               content: episodePlaylistPicker)
        .onChange(of: detailEpisodeActivityScope) {
            if episodePlaylist?.scope != detailEpisodeActivityScope { episodePlaylist = nil }
            #if os(tvOS)
            if episodePlaylistReturn?.scope != detailEpisodeActivityScope { episodePlaylistReturn = nil }
            if episodePlaybackReturn?.scope != detailEpisodeActivityScope { episodePlaybackReturn = nil }
            if episodeSeriesReturn?.scope != detailEpisodeActivityScope { episodeSeriesReturn = nil }
            episodeShelfReturnFocus = nil
            #endif
        }
        #if os(tvOS)
        .onAppear(perform: restoreEpisodeSeriesReturnFocus)
        .onChange(of: message) { _, currentMessage in
            if currentMessage == nil { restoreEpisodeSeriesReturnFocus() }
        }
        #endif
        #endif
        .sheet(item: $addingToList) { kind in
            if kidsModePolicy.allows(.editLibrary), let server = catalog.server {
                AddToLibraryListView(client: LibraryListsClient(server: server), kind: kind, item: current)
            }
        }
        #if os(iOS)
        .sheet(item: $personSortSyncPresentation) { presentation in
            MoonbasePeopleSortView(session: presentation.scope.session) {
                personFilmographyScope == presentation.scope
            }
        }
        #endif
        #if os(iOS)
        .onAppear {
            if item.type == "Playlist", UIDevice.current.userInterfaceIdiom == .phone { visiblePlaylistVisit = UUID() }
        }
        .onDisappear { visiblePlaylistVisit = nil }
        .onAppear {
            if item.type == "Movie" || item.type == "Episode", playDownloadedOriginal != nil { visibleOriginalVisit = UUID() }
        }
        .onDisappear { visibleOriginalVisit = nil }
        .onAppear {
            if item.type == "Series" || item.type == "Season" { episodeDownloadVisit = UUID() }
        }
        .onDisappear {
            episodeDownloadVisit = nil
            episodeDownloadPresentation = nil
        }
        .onChange(of: episodeDownloadContext) {
            if episodeDownloadPresentation != episodeDownloadContext { episodeDownloadPresentation = nil }
        }
        .sheet(item: $episodeDownloadPresentation, content: episodeDownloadSheet)
        .task(id: playlistMovePreview) { await refreshPlaylistBrowse() }
        .sheet(item: $playlistBrowsePanel) { panel in
            if let snapshot = currentPlaylistBrowse {
                JellyfinPlaylistViewSettings(panel: panel, mediaTypes: Set(snapshot.entries.map(\.type)).sorted(),
                                             options: playlistBrowseOptions) { options in
                    guard currentPlaylistBrowse?.preview == snapshot.preview else { return false }
                    playlistBrowseOptions = options
                    return true
                }
            }
        }
        #endif
        #if os(iOS) || os(tvOS)
        .task(id: playlistRenameScope) { await refreshPlaylistRenameAvailability() }
        .onChange(of: playlistRenameScope) {
            if renamingPlaylist?.scope != playlistRenameScope { renamingPlaylist = nil }
            #if os(iOS)
            playlistBrowseOptions = .init()
            playlistBrowsePanel = nil
            #endif
        }
        .sheet(item: $renamingPlaylist, onDismiss: playlistRenameDismissed, content: playlistRenameSheet)
        #endif
        .sheet(item: $editingList, onDismiss: {
            Task {
                await load()
                #if os(tvOS)
                if editPlaylistRemovalScope != nil { tvPlaybackActionFocus = .moreActions }
                #endif
            }
        }) { destination in
            if kidsModePolicy.allows(.editLibrary), let server = catalog.server, let kind = LibraryListKind(item: current) {
                EditLibraryListView(client: LibraryListsClient(server: server), list: current, kind: kind,
                                    playlistRemovalScope: editPlaylistRemovalScope,
                                    isPlaylistRemovalCurrent: { editPlaylistRemovalScope == $0 },
                                    permitsPlaylistMoves: permitsUnfilteredPlaylistMoves,
                                    startsReordering: destination == .reorder)
            }
        }
        .sheet(isPresented: $editingMetadata) {
            if let session = metadataSession, canEditMetadata {
                TitleMetadataEditorView(client: ServerAdministrationClient(session: session), itemID: current.id) {
                    Task { await load() }
                }
            }
        }
        .sheet(item: $editingArtwork) { selection in
            TitleArtworkEditorView(client: TitleArtworkClient(session: selection.session, itemType: selection.itemType), itemID: selection.itemID,
                                   itemType: selection.itemType, isCurrent: { artworkIsCurrent(selection) }) {
                Task {
                    guard artworkIsCurrent(selection) else { return }
                    await load()
                }
            }
        }
        #if os(iOS) || os(tvOS)
        .task(id: artistShuffleSelection) { await refreshArtistShuffleAvailability() }
        #endif
        #if os(tvOS)
        .task(id: tvPersonSortImport) { [request = tvPersonSortImport] in
            if let request { await importTVPersonSort(request) }
        }
        .onDisappear {
            tvPersonSortImport = nil
            tvPersonSortNotice = nil
        }
        #endif
        .onDisappear {
            playbackPreparation?.cancel()
            episodeActivityTask?.cancel()
        }
        .confirmationDialog("Download Quality", isPresented: $choosingDownloadQuality, titleVisibility: .visible) {
            ForEach(OfflineDownloadQuality.allCases) { quality in
                Button(quality.title) { downloadSelected(quality) }
            }
        }
        .alert("Media Details", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func beginArtworkEditing() {
        guard let accounts, let session = artworkSession, accounts.active == session else { return }
        editingArtwork = ArtworkSelection(itemID: current.id, itemType: current.type,
                                          session: session, profileRevision: accounts.activeProfileRevision)
    }

    private func artworkIsCurrent(_ selection: ArtworkSelection) -> Bool {
        guard let accounts else { return false }
        return accounts.active == selection.session && accounts.activeProfileRevision == selection.profileRevision
            && !accounts.kidsMode.isEnabled && artworkSession == selection.session
            && current.id == selection.itemID && current.type == selection.itemType
    }

    #if os(iOS)
    private struct EpisodeDownloadPresentation: Equatable, Identifiable {
        let id: UUID
        let target: JellyfinEpisodeDownloadTarget
        let owner: ServerSession
        let profileRevision: UUID
    }

    private var episodeDownloadContext: EpisodeDownloadPresentation? {
        guard UIDevice.current.userInterfaceIdiom == .phone, quickLookActions == nil, download != nil,
              kidsModePolicy.allows(.download), kidsModePolicy.allows(current), current.id == item.id,
              let owner = catalog.server?.session, owner.kind == .jellyfin, let accounts, accounts.active == owner,
              let visit = episodeDownloadVisit, let target = JellyfinEpisodeDownloadTarget(title: current) else { return nil }
        return EpisodeDownloadPresentation(id: visit, target: target, owner: owner, profileRevision: accounts.activeProfileRevision)
    }

    private func episodeDownloadSheet(_ presentation: EpisodeDownloadPresentation) -> some View {
        JellyfinEpisodeDownloadSheet(client: JellyfinEpisodeDownloadBatchClient(server: MediaServer(session: presentation.owner)),
                                     target: presentation.target, isCurrent: {
                                         episodeDownloadPresentation == presentation && episodeDownloadContext == presentation
                                     }, enqueue: { episodes, quality in
                                         guard episodeDownloadPresentation == presentation, episodeDownloadContext == presentation,
                                               let download else { return }
                                         for episode in episodes where kidsModePolicy.allows(episode) {
                                             download(episode, quality)
                                         }
                                     })
    }
    #endif

    private func downloadSelected(_ quality: OfflineDownloadQuality) {
        guard kidsModePolicy.allows(.download), kidsModePolicy.allows(current) else { return }
        var selected = current
        selected.preferredMediaSourceID = mediaSourceID
        #if os(iOS)
        if quality == .mobile360p, let scope = explicitMovieAudioScope, let index = trackSelection.audioIndex,
           JellyfinMobileMovieAudio.canonicalSource(for: selected) != nil {
            guard phonePreplayTrackScope == scope, trackSelection.sourceID == scope.sourceID,
                  let audio = JellyfinMobileMovieAudio(item: selected, index: index) else {
                message = String(localized: JellyfinMobileMovieAudio.unavailable)
                return
            }
            selected.jellyfinMobileMovieAudio = audio
        }
        #endif
        download?(selected, quality)
    }

    private var detailScroll: MediaDetailLayout {
        MediaDetailLayout(style: detailStyle,
                          classic: { AnyView(stackedDetail(classicStacks: $0)) },
                          premiere: { AnyView(premiereDetail(height: $0, showsScrollControl: $1)) },
                          content: otherDetailLayouts)
    }

    private func otherDetailLayouts() -> AnyView {
        switch detailStyle {
        case .modern: return AnyView(modernDetail)
        case .spotlight: return AnyView(spotlightDetail)
        case .quickLook:
            guard let quickLookActions else { return AnyView(EmptyView()) }
            return AnyView(quickLookDetail(quickLookActions))
        case .frost: return AnyView(frostDetail)
        case .classic, .nouveau, .minimalist, .stage, .premiere: return AnyView(stackedDetail())
        }
    }

    private func stackedDetail(classicStacks: Bool = true) -> MediaDetailStackedScroll {
        MediaDetailStackedScroll(header: header(classicStacks: classicStacks),
                                 children: current.hasChildren ? AnyView(childSection) : nil,
                                 sections: detailStyle == .minimalist ? AnyView(minimalistDetails) : AnyView(additionalSections))
    }

    private func header(classicStacks: Bool) -> AnyView {
        let content: AnyView
        switch detailStyle {
        case .classic:
            content = AnyView(NativeTitleClassic(posterWidth: detailPosterWidth, summaryMinimum: 270, prefersStacked: classicStacks,
                poster: poster, summary: VStack(alignment: classicStacks ? .center : .leading, spacing: 15) {
                    title
                    titleMetadata
                    playbackStatus
                    overview
                }
                .frame(maxWidth: .infinity, alignment: classicStacks ? .center : .leading)
                .multilineTextAlignment(classicStacks ? .center : .leading),
                actions: VStack(spacing: 14) {
                    actions
                    additionalActions
                }))
        case .nouveau:
            content = AnyView(VStack(alignment: .leading, spacing: 15) {
                backdrop
                title
                titleMetadata
                playbackStatus
                actions
                additionalActions
                overview
            })
        case .minimalist:
            content = AnyView(VStack(alignment: .leading, spacing: 15) {
                backdrop
                title
                playbackStatus
                primaryPlaybackAction
            })
        case .stage:
            content = AnyView(NativeTitleStage(posterWidth: detailPosterWidth, summaryMinimum: 270, poster: poster,
                primary: primaryPlaybackAction, summary: VStack(alignment: .leading, spacing: 15) {
                    title
                    titleMetadata
                    playbackStatus
                    secondaryActions
                    additionalActions
                    overview
                }))
        case .modern, .spotlight, .premiere, .quickLook, .frost:
            content = AnyView(EmptyView())
        }
        #if os(tvOS)
        return AnyView(content.focusSection())
        #else
        return content
        #endif
    }

    private func premiereDetail(height: CGFloat, showsScrollControl: Bool) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    AnyView(premiereHero(height: height, showsScrollControl: showsScrollControl, scroll: scroll))
                    VStack(alignment: .leading, spacing: 24) {
                        VStack(alignment: .leading, spacing: 15) {
                            additionalActions
                            overview
                        }
                        .padding(.horizontal, CatalogLayout.inset)
                        if current.hasChildren { childSection }
                        if !kidsModePolicy.enabled {
                            NativePremiereMediaSections(details: premiereSourceDetails, showsVersions: canChooseVersion,
                                version: mediaVersionPicker.accessibilityIdentifier("detail.premiere.version"),
                                trackSelection: canChoosePlaybackTracks ? $trackSelection : nil)
                                .padding(.horizontal, CatalogLayout.inset)
                                #if os(tvOS)
                                .focusSection()
                                #endif
                        }
                        additionalSections
                    }
                    .id("premiere.sections")
                }
                .padding(.bottom, CatalogLayout.inset)
            }
        }
    }

    private func premiereHero(height: CGFloat, showsScrollControl: Bool, scroll: ScrollViewProxy) -> some View {
        NativeTitleBackdropHeader(minimumHeight: height, inset: CatalogLayout.inset,
            artwork: MediaArtwork(catalog: catalog, item: current, wide: true, prominent: true),
            information: VStack(spacing: 10) {
                title
                titleMetadata
                playbackStatus
            }, actions: VStack(spacing: 14) {
                actions
                if !kidsModePolicy.enabled, let ratings = NativeTitleRatings(item: current) {
                    NativePremiereRatingsStrip(ratings: ratings)
                }
                if showsScrollControl && hasPremiereSections {
                    Button("More Details", systemImage: "chevron.down") {
                        withAnimation(.smooth) { scroll.scrollTo("premiere.sections", anchor: .top) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("detail.premiere.more")
                }
            })
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail.premiere.hero")
            #if os(tvOS)
            .focusSection()
            #endif
    }

    private var premiereSourceDetails: NativeTitleMediaDetails? {
        NativeTitleMediaDetails(item: current, sourceID: mediaSourceID)
    }

    private var canChoosePlaybackTracks: Bool {
        guard current.isPlayable, !kidsModePolicy.enabled, syncPlay?.group == nil,
              premiereSourceDetails?.sourceID?.isEmpty == false, let kind = catalog.server?.session.kind else { return false }
        let offersPlexTracks = premiereSourceDetails?.plexPreplayCaptions != nil || premiereSourceDetails?.plexPreplayAudio != nil
        return kind == .jellyfin || kind == .emby || (kind == .plex && offersPlexTracks)
    }

    #if os(iOS)
    private var phonePreplayTrackScope: PreplaySubtitleScope? {
        guard UIDevice.current.userInterfaceIdiom == .phone, detailStyle == .nouveau, canChoosePlaybackTracks,
              ["Movie", "Episode", "Video", "MusicVideo"].contains(current.type),
              let session = catalog.server?.session, session.kind == .jellyfin, let accounts, accounts.active == session,
              let sourceID = premiereSourceDetails?.sourceID else { return nil }
        return .init(session: session, profileRevision: accounts.activeProfileRevision, itemID: current.id, sourceID: sourceID)
    }
    #endif

    private var preplaySubtitleScope: PreplaySubtitleScope? {
        #if os(iOS)
        return phonePreplayTrackScope
        #elseif os(tvOS)
        guard detailStyle == .nouveau, canChoosePlaybackTracks, !tvPlaybackIsPresented,
              current.type == "Movie" || current.type == "Episode",
              let session = catalog.server?.session, session.kind == .jellyfin, let accounts,
              accounts.active == session, let sourceID = premiereSourceDetails?.sourceID else { return nil }
        return .init(session: session, profileRevision: accounts.activeProfileRevision, itemID: current.id, sourceID: sourceID)
        #else
        return nil
        #endif
    }

    private struct PrimarySeriesSubtitleContext {
        let source: PreplaySubtitleScope
        let series: JellyfinSeriesPrimarySubtitleChoices.Scope
    }

    private var usesPrimarySeriesSubtitles: Bool {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        #endif
        return current.type == "Episode" && detailStyle == .nouveau && catalog.server?.session.kind == .jellyfin
    }

    private var primarySeriesSubtitleContext: PrimarySeriesSubtitleContext? {
        guard usesPrimarySeriesSubtitles, let source = preplaySubtitleScope,
              mediaSourceID == nil || mediaSourceID == source.sourceID,
              current.mediaSources?.filter({ $0.id == source.sourceID }).count == 1,
              let seriesID = current.seriesID,
              let series = JellyfinSeriesPrimarySubtitleChoices.Scope(session: source.session, seriesID: seriesID) else { return nil }
        return .init(source: source, series: series)
    }

    private var resolvedPlaybackTrackSelection: PlaybackTrackSelection {
        guard usesPrimarySeriesSubtitles else { return trackSelection }
        var selection = trackSelection
        selection.changeSource(to: premiereSourceDetails?.sourceID)
        guard let context = primarySeriesSubtitleContext, let details = premiereSourceDetails else {
            selection.subtitles = .automatic
            return selection
        }
        if explicitPrimarySubtitleScope != context.source {
            selection.subtitles = JellyfinSeriesPrimarySubtitleChoices(data: primarySeriesSubtitleChoices)
                .restored(for: context.series, in: details.subtitles) ?? .automatic
        }
        return selection
    }

    private var rememberedSeriesAudioIndex: Int? {
        guard let context = primarySeriesSubtitleContext, explicitSeriesAudioScope != context.source,
              let details = premiereSourceDetails else { return nil }
        return JellyfinSeriesAudioChoices(data: seriesAudioChoices).restored(for: context.series, in: details.audio)
    }

    private func preplayAudioSelection(sourceID: String) -> Binding<Int?> {
        let itemID = current.id
        let scope = preplaySubtitleScope
        return Binding(
            get: { (trackSelection.sourceID == sourceID ? trackSelection.audioIndex : nil) ?? rememberedSeriesAudioIndex },
            set: { index in
                guard current.id == itemID, preplaySubtitleScope == scope, canChoosePlaybackTracks,
                      let details = premiereSourceDetails, details.sourceID == sourceID else { return }
                if let index, details.audio.filter({ $0.id == index }).count != 1 { return }
                trackSelection.changeSource(to: sourceID)
                trackSelection.audioIndex = index
                explicitSeriesAudioScope = primarySeriesSubtitleContext?.source
                if current.type == "Movie" { explicitMovieAudioScope = scope }
            }
        )
    }

    private func selectPreplayPrimarySubtitle(_ choice: PlaybackSubtitleChoice, itemID: String, sourceID: String,
                                         in scope: PreplaySubtitleScope?) {
        guard current.id == itemID, preplaySubtitleScope == scope, canChoosePlaybackTracks,
              let details = premiereSourceDetails, details.sourceID == sourceID else { return }
        if case .track(let id) = choice, details.subtitles.filter({ $0.id == id }).count != 1 { return }
        trackSelection.changeSource(to: sourceID)
        trackSelection.subtitles = choice
        explicitPrimarySubtitleScope = scope
        guard let context = primarySeriesSubtitleContext else { return }
        var choices = JellyfinSeriesPrimarySubtitleChoices(data: primarySeriesSubtitleChoices)
        if choices.remember(choice, for: context.series, in: details.subtitles) {
            primarySeriesSubtitleChoices = choices.data
        }
    }

    private var preplaySubtitleDownload: JellyfinPreplaySubtitleDownload? {
        guard let scope = preplaySubtitleScope, let approval = approvedPreplaySubtitleSearch, approval.scope == scope,
              let edition = premiereSourceDetails, edition.sourceID == scope.sourceID else { return nil }
        let initialLanguage = RemoteSubtitleSearchLanguages.initialLanguage(
            preferred: approval.primaryLanguage, subtitleLanguages: edition.subtitles.compactMap(\.language),
            audioLanguages: edition.audio.compactMap(\.language)
        )
        return .init(client: scope.client, initialLanguage: initialLanguage, isCurrent: { preplaySubtitleScope == scope },
                     activate: { try await activatePreplaySubtitle($0, in: scope) })
    }

    private func activatePreplaySubtitle(_ download: DownloadedSubtitleSelection, in scope: PreplaySubtitleScope) async throws -> Bool {
        guard preplaySubtitleScope == scope else { return false }
        var refreshed = try await catalog.details(for: current)
        try Task.checkCancellation()
        guard preplaySubtitleScope == scope, let source = refreshed.mediaSources?.first(where: { $0.id == scope.sourceID }) else {
            return false
        }
        let matches = source.subtitleStreams?.tracks.filter { $0.matchesSourceMetadata(of: download.track) }
        guard matches?.count == 1, let track = matches?.first,
              source.mediaInformation?.tracks.filter({ $0.kind == .subtitle && $0.id == track.id }).count == 1 else {
            return false
        }
        refreshed.seasonContextID = current.seasonContextID
        refreshed.seasonContextNumber = current.seasonContextNumber
        var selection = trackSelection
        selection.changeSource(to: scope.sourceID)
        selection.refreshAudioIndex(for: scope.sourceID, before: premiereSourceDetails?.audio ?? [],
                                    after: source.mediaInformation?.tracks ?? [])
        selection.subtitles = .track(track.id)
        fetched = refreshed
        trackSelection = selection
        if let context = primarySeriesSubtitleContext { explicitPrimarySubtitleScope = context.source }
        return true
    }

    private func resetTrackSelection() {
        trackSelection = PlaybackTrackSelection()
        trackSelection.changeSource(to: premiereSourceDetails?.sourceID)
        explicitPrimarySubtitleScope = nil
        explicitSeriesAudioScope = nil
        explicitMovieAudioScope = nil
    }

    private var hasPremiereSections: Bool {
        if current.hasChildren { return true }
        guard !kidsModePolicy.enabled else { return false }
        return current.overview?.isEmpty == false || canChooseVersion || premiereSourceDetails != nil
            || !trailers.isEmpty || !linkedTrailers.isEmpty || !visibleExtras.isEmpty || !visibleRelated.isEmpty || !reviews.isEmpty
            || !visibleCredits.isEmpty || !visibleStudioItems.isEmpty || parentCollectionCount > 0
    }

    private var modernDetail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                NativeTitleBackdropHeader(minimumHeight: artHeight, inset: CatalogLayout.inset, alignment: .leading,
                    artwork: MediaArtwork(catalog: catalog, item: current, wide: true, prominent: true),
                    information: VStack(alignment: .leading, spacing: 10) {
                        title
                        titleMetadata
                        playbackStatus
                        overview
                    }, actions: actions)
                VStack(alignment: .leading, spacing: 12) { additionalActions }
                    .padding(.horizontal, CatalogLayout.inset)
                titleTabs
                AnyView(selectedTitleContent)
            }
            .padding(.bottom, CatalogLayout.inset)
        }
    }

    private var spotlightDetail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                NativeTitleBackdropHeader(minimumHeight: artHeight + 48, inset: CatalogLayout.inset, alignment: .leading,
                    artwork: MediaArtwork(catalog: catalog, item: current, wide: true, prominent: true),
                    information: VStack(alignment: .leading, spacing: 10) {
                        title
                        titleMetadata
                        playbackStatus
                    }, actions: actions)
                VStack(alignment: .leading, spacing: 14) {
                    overview
                    additionalActions
                }
                .padding(.horizontal, CatalogLayout.inset)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: spotlightCardWidth), spacing: 14)], spacing: 16) {
                    ForEach(visibleTitleSections) { section in
                        let items = spotlightItems(section)
                        let artworkItem = items?.first ?? current
                        let count: Int? = switch section {
                        case .reviews: reviews.count
                        case .studios: visibleStudioItems.count
                        case .collections: parentCollectionCount
                        case .chapters: titleChapters.count
                        default: items?.count
                        }
                        NativeSpotlightCard(section: section,
                            artwork: MediaArtwork(catalog: catalog, item: artworkItem, wide: true), count: count,
                            titleOverride: section == .cast ? peopleSectionLabel : nil) {
                            lastSpotlightCard = section
                            spotlightSection = section
                        }
                        .focused($focusedSpotlightCard, equals: section)
                    }
                }
                .padding(.horizontal, CatalogLayout.inset)
                #if os(tvOS)
                .focusSection()
                #endif
            }
            .padding(.bottom, CatalogLayout.inset)
        }
    }

    private var spotlightCardWidth: CGFloat {
        #if os(tvOS)
        260
        #else
        dynamicTypeSize.isAccessibilitySize ? 280 : (sizeClass == .regular ? 220 : 150)
        #endif
    }

    @ViewBuilder private func spotlightContent(_ section: NativeTitleSection) -> some View {
        if visibleTitleSections.contains(section) {
            if let items = spotlightItems(section) {
                spotlightGrid(items, wide: [.episodes, .trailers, .extras].contains(section), includesEpisodeActivity: section == .episodes)
            } else if section == .episodes {
                episodeContent { spotlightGrid($0, wide: true, includesEpisodeActivity: true) }
            } else if section == .details {
                titleFacts
            } else if section == .chapters {
                chapterLinks(usesGrid: true) { chapter in
                    spotlightChapter = chapter
                    spotlightSection = nil
                }
            } else if section == .studios {
                TitleStudioLinks(studios: visibleStudioItems) { selected in
                    spotlightDestination = selected
                    spotlightSection = nil
                }
            } else if section == .collections {
                parentCollectionsContent { selected in
                    spotlightDestination = selected
                    spotlightSection = nil
                }
            } else if section == .reviews {
                TitleReviewsShelf(reviews: reviews)
            }
        }
    }

    private func spotlightItems(_ section: NativeTitleSection) -> [MediaItem]? {
        switch section {
        case .items, .seasons: children
        case .episodes where current.type == "Season": children.map(withSeasonContext)
        case .cast: castItems(visibleCredits)
        case .trailers: trailers
        case .extras: visibleExtras
        case .related: visibleRelated
        default: nil
        }
    }

    private func spotlightGrid(_ items: [MediaItem], wide: Bool, includesEpisodeActivity: Bool = false) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: wide ? spotlightCardWidth : CatalogLayout.posterWidth(sizeClass)), spacing: 16)],
                  spacing: 18) {
            ForEach(items) { title in
                let activity = includesEpisodeActivity ? detailEpisodeActivityMenu(for: title) : nil
                let tile = MediaTile(catalog: catalog, item: title, wide: wide,
                                     boundsArtworkInteraction: activity != nil) { selected in
                    spotlightDestination = selected
                    spotlightSection = nil
                }
                if let activity {
                    tile.contextMenu { activity.actions }
                        #if os(tvOS)
                        .focused($spotlightEpisodeFocus, equals: title.id)
                        #endif
                } else {
                    tile
                }
            }
        }
        .padding(.horizontal, CatalogLayout.inset)
    }

    private func spotlightDismissed() {
        if let item = spotlightDestination {
            spotlightDestination = nil
            open(item)
        } else if let chapter = spotlightChapter {
            spotlightChapter = nil
            playChapter(chapter)
        } else {
            focusedSpotlightCard = lastSpotlightCard
        }
    }

    private func quickLookDetail(_ controls: NativeQuickLookActions) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if controls.placement == .drawer {
                    NativeTitleBackdropHeader(minimumHeight: min(320, artHeight), inset: CatalogLayout.inset, alignment: .leading,
                        artwork: MediaArtwork(catalog: catalog, item: current, wide: true, prominent: true),
                        information: quickLookInformation, actions: actions)
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        if dynamicTypeSize.isAccessibilitySize {
                            poster.frame(width: 100)
                            quickLookInformation
                        } else {
                            HStack(alignment: .bottom, spacing: 16) {
                                poster.frame(width: 100)
                                quickLookInformation
                            }
                        }
                        actions
                    }
                    .padding(.horizontal, CatalogLayout.inset)
                }
                VStack(alignment: .leading, spacing: 14) {
                    overview
                    additionalActions
                }
                .padding(.horizontal, CatalogLayout.inset)
                if current.hasChildren { childSection }
                if !kidsModePolicy.enabled, !visibleCredits.isEmpty { personShelf(visibleCredits) }
            }
            .padding(.bottom, CatalogLayout.inset)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Button("Close", systemImage: "xmark", action: controls.close)
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("detail.quickLook.close")
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, CatalogLayout.inset)
                .padding(.vertical, 8)
                .background(.regularMaterial)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button("Full Details", systemImage: "arrow.up.right", action: controls.openFull)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("detail.quickLook.fullDetails")
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, CatalogLayout.inset)
                .padding(.vertical, 12)
                .background(.regularMaterial)
        }
    }

    private var quickLookInformation: some View {
        VStack(alignment: .leading, spacing: 10) {
            title
            titleMetadata
            if let studio = studioItems.first {
                LabeledContent("Studio", value: studio.name)
                    .font(.subheadline)
            }
            playbackStatus
        }
    }

    private var frostDetail: some View {
        NativeTitleFrost(artwork: MediaArtwork(catalog: catalog, item: current, wide: true, prominent: true),
            panel: VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    title
                    titleMetadata
                    playbackStatus
                    #if os(iOS)
                    localIssueAction
                    localSeerrWatchlistAction
                    localSeerrRequestActions
                    #endif
                }
                .padding(.horizontal, CatalogLayout.inset)
                titleTabs
                AnyView(selectedTitleContent)
            }, actions: ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actionButtons }
                ScrollView(.horizontal) {
                    HStack(spacing: 10) { actionButtons }
                }
            })
    }

    private var visibleTitleSections: [NativeTitleSection] {
        var sections: Set<NativeTitleSection> = []
        if current.type == "BoxSet" && !children.isEmpty { sections.insert(.items) }
        if current.type == "Series" && !children.isEmpty { sections.insert(.seasons) }
        if current.type == "Season" && !children.isEmpty || current.type == "Episode" && current.seriesID != nil {
            sections.insert(.episodes)
        }
        if !visibleCredits.isEmpty { sections.insert(.cast) }
        if !visibleStudioItems.isEmpty { sections.insert(.studios) }
        if !titleChapters.isEmpty { sections.insert(.chapters) }
        if !trailers.isEmpty && linkedTrailers.isEmpty { sections.insert(.trailers) }
        if !visibleExtras.isEmpty { sections.insert(.extras) }
        if parentCollectionCount > 0 { sections.insert(.collections) }
        if !visibleRelated.isEmpty { sections.insert(.related) }
        if !reviews.isEmpty { sections.insert(.reviews) }
        if !metadata.isEmpty || current.mediaSources?.isEmpty == false || current.communityRating != nil {
            sections.insert(.details)
        }
        return NativeTitleSection.available(for: detailStyle, itemType: current.type, loaded: sections,
            allowsExpandedInformation: !kidsModePolicy.enabled)
    }

    @ViewBuilder private var titleTabs: some View {
        if !visibleTitleSections.isEmpty {
            NativeTitleSectionTabs(sections: visibleTitleSections, selection: titleSectionSelection.resolved(in: visibleTitleSections),
                inset: CatalogLayout.inset, peopleTitle: peopleSectionLabel, select: { titleSectionSelection.select($0) })
        }
    }

    @ViewBuilder private var selectedTitleContent: some View {
        switch titleSectionSelection.resolved(in: visibleTitleSections) {
        case .overview:
            VStack(alignment: .leading, spacing: 14) {
                overview
                additionalActions
            }
            .padding(.horizontal, CatalogLayout.inset)
        case .items, .seasons: childSection
        case .episodes: titleEpisodes
        case .cast: personShelf(visibleCredits)
        case .studios: TitleStudioLinks(studios: visibleStudioItems, open: open)
        case .chapters: chapterLinks(play: playChapter)
        case .trailers: shelf("Trailers", items: trailers, wide: true)
        case .extras: shelf("Extras", items: visibleExtras, wide: true)
        case .collections: parentCollectionsContent(open: open)
        case .related: shelf("More Like This", items: visibleRelated)
        case .reviews: TitleReviewsShelf(reviews: reviews)
        case .details: titleFacts
        case nil: EmptyView()
        }
    }

    @ViewBuilder private var titleEpisodes: some View {
        if current.type == "Season" {
            childSection
        } else {
            if current.type == "Series" && detailStyle == .frost { childSection }
            episodeContent { episodes in
                episodeShelf(episodes)
            }
        }
    }

    @ViewBuilder private func episodeContent<Content: View>(@ViewBuilder _ content: @escaping ([MediaItem]) -> Content) -> some View {
        let isSeries = current.type == "Series"
        if let seriesID = isSeries ? current.id : current.seriesID {
            let seasonID = isSeries ? nil : (current.seasonContextID ?? current.seasonID).flatMap { $0.isEmpty ? nil : $0 }
            let seasonNumber = isSeries ? nil : (current.seasonContextNumber ?? current.parentIndexNumber)
            NativeTitleEpisodes(catalog: catalog, seriesID: seriesID, seasonID: seasonID,
                seasonNumber: seasonNumber, content: content)
                .id("\(seriesID):\(seasonID ?? ""):\(seasonNumber ?? -1)")
        }
    }

    private var titleFacts: some View {
        let source = current.mediaSources?.first { $0.id == mediaSourceID } ?? current.mediaSources?.first
        let version = source.flatMap { source in
            if let name = source.name, !name.isEmpty { return name }
            return source.container?.uppercased()
        }
        let studios = detailStyle == .frost ? visibleStudioItems.map(\.name) : []
        return VStack(alignment: .leading, spacing: 10) {
            if !metadata.isEmpty { Text(metadata) }
            if !studios.isEmpty {
                LabeledContent("Studios", value: studios.formatted(.list(type: .and)))
            }
            if let communityRating = current.communityRating {
                LabeledContent("Community Rating", value: communityRating.formatted(.number.precision(.fractionLength(1))))
            }
            if let version, !version.isEmpty {
                LabeledContent("Version", value: version)
            }
            if metadata.isEmpty && studios.isEmpty && current.communityRating == nil && (version?.isEmpty ?? true) {
                Text("No additional details.").foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, CatalogLayout.inset)
    }

    private var backdrop: some View {
        MediaArtwork(catalog: catalog, item: current, wide: true, prominent: true)
            .frame(height: artHeight)
            .clipShape(.rect(cornerRadius: 22))
    }

    private var poster: some View {
        Color.clear.aspectRatio(2.0 / 3, contentMode: .fit)
            .overlay { MediaArtwork(catalog: catalog, item: current, prominent: true) }
            .clipShape(.rect(cornerRadius: 22))
    }

    private var title: some View {
        Text(current.name)
            .nativeThemeFont(.largeTitle, weight: .bold)
            .nativeThemeTextGlow()
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("detail.style.\(detailStyle.rawValue)")
    }

    @ViewBuilder private var titleMetadata: some View {
        if !metadata.isEmpty {
            Text(metadata).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var playbackStatus: some View {
        if kidsModePolicy.allows(.liveTV), let server = catalog.server, server.session.kind != .plex,
           current.type == "Recording" || current.tags?.contains(where: {
               $0.caseInsensitiveCompare(MoonbaseIncompleteRecording.itemTag) == .orderedSame
           }) == true {
            MoonbaseRecordingDetailStatus(client: .init(session: server.session), recordingID: current.id)
        }
        if current.progress > 0, current.userData?.played != true {
            ProgressView(value: current.progress)
                .accessibilityLabel("Playback progress")
        }
    }

    #if os(iOS)
    private var bookReadScope: JellyfinBookReadScope? {
        guard UIDevice.current.userInterfaceIdiom == .phone,
              current.id == item.id, current.type == item.type, quickLookActions == nil,
              let session = catalog.server?.session, accounts?.active == session,
              accounts?.kidsMode.isEnabled == false, kidsModePolicy.allows(.markWatched) else { return nil }
        return JellyfinBookReadScope(session: session, item: current)
    }
    #endif

    @ViewBuilder private var additionalActions: some View {
        if !linkedTrailers.isEmpty {
            TrailerChooserButton(choices: TrailerChoice.make(local: trailers, remote: []) + linkedTrailers,
                                 play: play, prefersExternal: opensTrailersExternally)
        }
        if current.type == "Photo" {
            PhotoGalleryButton(catalog: catalog, photo: current)
                .buttonStyle(.borderedProminent)
        } else if current.type == "PhotoAlbum" || children.contains(where: { $0.type == "Photo" }) {
            PhotoGalleryButton(catalog: catalog, album: current)
                .buttonStyle(.bordered)
        }
        #if os(iOS)
        if let server = catalog.server, server.session.kind != .plex {
            if kidsModePolicy.allows(.read), current.type == "Book" {
                let scope = bookReadScope
                let revision = accounts?.activeProfileRevision
                NativeBookReaderButton(server: server, item: current, readScope: scope, isCurrent: {
                    scope != nil && scope == bookReadScope && revision == accounts?.activeProfileRevision
                }, didUpdateReadState: { updated in
                    guard scope == bookReadScope, revision == accounts?.activeProfileRevision,
                          updated.id == current.id else { return }
                    fetched = updated
                    catalog.applyVerifiedBookReadState(updated, session: server.session)
                })
            } else if kidsModePolicy.allows(.systemPreview), current.type == "Photo" {
                DocumentPreviewButton(server: server, item: current)
            } else if kidsModePolicy.allows(.download), current.type == "Series" {
                SmartDownloadControl(library: downloads, session: server.session, series: current)
                AutoDownloadSeriesControl(library: downloads, session: server.session, series: current)
                ManualDownloadSeriesKeepButton(seriesID: current.id, accountID: server.session.accountID)
                    .buttonStyle(.bordered)
            }
        }
        #endif
        if detailStyle != .premiere { mediaVersionPicker }
        #if os(iOS)
        localIssueAction
        localSeerrWatchlistAction
        localSeerrRequestActions
        if let scope = phonePreplayTrackScope, let details = premiereSourceDetails {
            JellyfinPhonePreplayTrackPicker(kind: .audio, sourceID: scope.sourceID, tracks: details.audio,
                                           isCurrent: { phonePreplayTrackScope == scope },
                                           primaryAudio: preplayAudioSelection(sourceID: scope.sourceID))
                .accessibilityIdentifier("detail.audio")
                .id(scope.profileRevision)
            JellyfinPhonePreplayTrackPicker(kind: .subtitles, sourceID: scope.sourceID, tracks: details.subtitles,
                                           isCurrent: { phonePreplayTrackScope == scope },
                                           primarySubtitle: Binding(
                                               get: { resolvedPlaybackTrackSelection.subtitles },
                                               set: { selectPreplayPrimarySubtitle($0, itemID: scope.itemID, sourceID: scope.sourceID, in: scope) }
                                           ),
                                           remoteDownload: preplaySubtitleDownload)
                .accessibilityIdentifier("detail.subtitles")
                .id(scope.profileRevision)
        }
        #elseif os(tvOS)
        if detailStyle == .nouveau, catalog.server?.session.kind == .jellyfin,
           canChoosePlaybackTracks, let details = premiereSourceDetails, let sourceID = details.sourceID {
            JellyfinTVPreplayAudioPicker(tracks: details.audio, selection: preplayAudioSelection(sourceID: sourceID))
                .accessibilityIdentifier("detail.audio")
            let itemID = current.id
            let scope = preplaySubtitleScope
            JellyfinTVPreplaySubtitlePicker(tracks: details.subtitles, selection: resolvedPlaybackTrackSelection.subtitles,
                                           select: { selectPreplayPrimarySubtitle($0, itemID: itemID, sourceID: sourceID, in: scope) },
                                           remoteDownload: preplaySubtitleDownload)
                .accessibilityIdentifier("detail.subtitles")
        }
        #endif
    }

    private var canChooseVersion: Bool {
        kidsModePolicy.allows(.chooseVersion) && (current.mediaSources?.count ?? 0) > 1
    }

    @ViewBuilder private var mediaVersionPicker: some View {
        if canChooseVersion, let sources = current.mediaSources {
            Group {
                #if os(tvOS)
                if catalog.server?.session.kind == .jellyfin {
                    JellyfinTVMediaVersionPicker(sources: sources, selection: $mediaSourceID)
                } else {
                    systemVersionPicker(sources)
                }
                #else
                systemVersionPicker(sources)
                #endif
            }
            .accessibilityIdentifier("detail.version")
        }
    }

    private func systemVersionPicker(_ sources: [MediaItem.Source]) -> some View {
        Picker("Version", selection: $mediaSourceID) {
            Text("Automatic").tag(String?.none)
            ForEach(sources) { source in
                Text(source.name ?? source.container?.uppercased() ?? "Video").tag(Optional(source.id))
            }
        }
        #if os(iOS)
        .pickerStyle(.menu)
        #endif
    }

    @ViewBuilder private var overview: some View {
        if !kidsModePolicy.enabled, let overview = current.overview, !overview.isEmpty {
            Text(overview)
                .font(.body)
                .foregroundStyle(.secondary)
                #if os(iOS)
                .textSelection(.enabled)
                #endif
        }
    }

    private var minimalistDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                showsMinimalistDetails.toggle()
            } label: {
                Label(showsMinimalistDetails ? "Hide Details" : "More Details",
                      systemImage: showsMinimalistDetails ? "chevron.up" : "chevron.down")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("detail.style.moreInfo")
            if showsMinimalistDetails { minimalistDetailsContents }
        }
        .padding(.horizontal, CatalogLayout.inset)
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private var minimalistDetailsContents: some View {
        VStack(alignment: .leading, spacing: 16) {
            titleMetadata
            secondaryActions
            additionalActions
            overview
            additionalSections
        }
    }

    @ViewBuilder private var additionalSections: some View {
        if !kidsModePolicy.enabled {
            if detailStyle == .classic || detailStyle == .nouveau {
                chapterLinks(showsHeading: true, play: playChapter)
            }
            if detailStyle != .minimalist,
               detailStyle != .stage || !["Series", "Season", "Episode"].contains(current.type),
               !visibleStudioItems.isEmpty {
                TitleStudioLinks(studios: visibleStudioItems, showsHeading: true, open: open)
            }
            if !trailers.isEmpty && linkedTrailers.isEmpty { shelf("Trailers", items: trailers, wide: true) }
            if !visibleExtras.isEmpty { shelf("Extras", items: visibleExtras, wide: true) }
            if !visibleCredits.isEmpty { personShelf(visibleCredits) }
            parentCollectionsContent(open: open)
            if !visibleRelated.isEmpty { shelf("More Like This", items: visibleRelated) }
            if !reviews.isEmpty { TitleReviewsShelf(reviews: reviews) }
        }
    }

    @ViewBuilder private func chapterLinks(showsHeading: Bool = false, usesGrid: Bool = false,
                                           play: @escaping (TitleChapter) -> Void) -> some View {
        let chapters = titleChapters
        if let server = catalog.server, !chapters.isEmpty {
            let restoresAudiobookFocus = current.isAudiobook && server.session.kind == .jellyfin
            #if os(tvOS)
            let restoresChapterFocus = restoresAudiobookFocus
                || (chapters.first?.verifiedArtworkItemID != nil && syncPlay?.group == nil)
            #else
            let restoresChapterFocus = restoresAudiobookFocus
            #endif
            TitleChapterLinks(chapters: chapters, itemID: current.id, server: server, showsHeading: showsHeading,
                              usesGrid: usesGrid, restoresPlaybackFocus: !usesGrid && restoresChapterFocus, play: play)
        }
    }

    private func playChapter(_ chapter: TitleChapter) {
        guard titleChapters.contains(chapter) else { return }
        #if os(tvOS)
        if chapter.verifiedArtworkItemID != nil, syncPlay?.group == nil {
            tvAlternateChapterPlayback = alternateJellyfinChapterScope
        }
        #endif
        playFromChapter?(chapter.playbackItem(itemForPlayback), chapter.startTicks)
    }

    private var detailPosterWidth: CGFloat {
        #if os(tvOS)
        320
        #else
        sizeClass == .regular ? 220 : 156
        #endif
    }

    private var actions: AnyView {
        AnyView(ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { actionButtons }
            VStack(alignment: .leading, spacing: 12) { actionButtons }
        })
    }

    @ViewBuilder private var actionButtons: some View {
        primaryPlaybackAction
        secondaryActionButtons
    }

    private var secondaryActions: AnyView {
        AnyView(ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { secondaryActionButtons }
            VStack(alignment: .leading, spacing: 12) { secondaryActionButtons }
        })
    }

    private var genreCollectionScope: LibraryGenreCollectionScope? {
        guard item.type == "BoxSet", libraryGenreCollectionScope?.collectionID == item.id else { return nil }
        return libraryGenreCollectionScope
    }

    private func authorizesGenreCollection(_ scope: LibraryGenreCollectionScope) -> Bool {
        catalog.server?.session == scope.session && scope.permits(active: accounts?.active, revision: accounts?.activeProfileRevision,
                                                                 restricted: kidsModePolicy.enabled)
    }

    private var playableMovieGenreCollection: LibraryGenreCollectionScope? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard let scope = genreCollectionScope, scope.type == .movies, authorizesGenreCollection(scope),
              children.contains(where: ContainerPlaybackPlanner.isPlayableCollectionVideo) else { return nil }
        return scope
    }

    private var containerPlaybackKind: ContainerPlaybackPlan.Kind? {
        if genreCollectionScope != nil { return playableMovieGenreCollection == nil ? nil : .collection }
        return ContainerPlaybackPlan.Kind(current, serverKind: catalog.server?.session.kind)
    }

    @ViewBuilder private var primaryPlaybackAction: some View {
        #if os(tvOS)
        if catalog.server?.session.kind == .jellyfin, kidsModePolicy.allows(.read),
           current.type == "Book", current.mediaType != "Audio" {
            TVBookReadingAvailabilityButton(resumesReading: (current.userData?.positionTicks ?? 0) > 0)
        } else {
            mediaPlaybackAction
        }
        #else
        mediaPlaybackAction
        #endif
    }

    #if os(iOS) || os(tvOS)
    private struct ArtistShuffleSelection: Equatable {
        let scope: ContainerPlaybackPlan.MusicBrowsingScope
        let artistID: String
    }

    private var artistShuffleSelection: ArtistShuffleSelection? {
        guard let scope = artistMusicBrowsingScope, kidsModePolicy.allows(.shuffle) else { return nil }
        return ArtistShuffleSelection(scope: scope, artistID: item.id)
    }

    private var canShuffleArtist: Bool {
        guard let selection = artistShuffleSelection else { return false }
        return confirmedArtistShuffle == selection
    }

    private func refreshArtistShuffleAvailability() async {
        guard !Task.isCancelled else { return }
        #if os(iOS)
        confirmedArtistShuffle = nil
        #endif
        guard let selection = artistShuffleSelection, let server = catalog.server else {
            confirmedArtistShuffle = nil
            return
        }
        let tracks = try? await server.jellyfinMusicTracks(for: selection.artistID, checksShuffleAvailability: true) {
            artistShuffleSelection == selection
        }
        guard !Task.isCancelled, artistShuffleSelection == selection else { return }
        confirmedArtistShuffle = tracks?.count == 2 ? selection : nil
    }
    #endif

    #if os(iOS) || os(tvOS)
    private var artistMusicBrowsingScope: ContainerPlaybackPlan.MusicBrowsingScope? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard item.type == "MusicArtist", current.type == "MusicArtist",
              current.id.caseInsensitiveCompare(item.id) == .orderedSame, playContainer != nil,
              let session = catalog.server?.session, session.kind == .jellyfin,
              let accounts, accounts.active == session, kidsModePolicy.allows(.play), syncPlay?.group == nil else { return nil }
        return .init(owner: session, profileRevision: accounts.activeProfileRevision)
    }

    private func prepareArtistPlayback(in scope: ContainerPlaybackPlan.MusicBrowsingScope, shuffle: Bool = false) {
        @MainActor func isCurrent() -> Bool {
            #if os(tvOS)
            guard !tvPlaybackIsPresented else { return false }
            #endif
            return artistMusicBrowsingScope == scope && (!shuffle || canShuffleArtist)
        }

        guard playbackPreparation == nil, isCurrent(), let server = catalog.server, let playContainer else { return }
        #if os(tvOS)
        lastTVContainerPlaybackAction = shuffle ? .shuffle : .primary
        #endif
        playbackPreparation = Task {
            defer { playbackPreparation = nil }
            do {
                let tracks = try await server.jellyfinMusicTracks(for: item.id, whileCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                if shuffle, tracks.count < 2 {
                    #if os(tvOS)
                    lastTVContainerPlaybackAction = .primary
                    if tvPlaybackActionFocus == .shuffle { tvPlaybackActionFocus = .primary }
                    #endif
                    confirmedArtistShuffle = nil
                    message = String(localized: "Shuffle requires at least two playable tracks.")
                    return
                }
                guard let plan = ContainerPlaybackPlanner.artist(in: shuffle ? tracks.shuffled() : tracks, scope: scope) else {
                    message = String(localized: "No playable tracks found.")
                    return
                }
                playContainer(plan)
            } catch where Task.isCancelled || !isCurrent() {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }
    #endif

    private func loadCatalogDetails() async throws -> MediaItem {
        #if os(iOS) || os(tvOS)
        let scope = artistMusicBrowsingScope
        do {
            return try await catalog.details(for: item)
        } catch MediaServerError.http(404) {
            // Jellyfin can list a music artist for a folder-scoped user while its direct item route returns 404.
            guard let scope, let server = catalog.server else { throw MediaServerError.http(404) }
            try Task.checkCancellation()
            guard artistMusicBrowsingScope == scope else { throw CancellationError() }
            let artist = try await server.jellyfinMusicArtist(item.id)
            try Task.checkCancellation()
            guard artistMusicBrowsingScope == scope else { throw CancellationError() }
            return catalog.resolved(artist)
        }
        #else
        return try await catalog.details(for: item)
        #endif
    }

    #if os(iOS)
    private var downloadedOriginalPlayback: (item: MediaItem, resumeTicks: Int64)? {
        guard let originalResumeTicks, current.type == "Movie" || (current.type == "Episode" && fetched?.id == current.id) else {
            return nil
        }
        let original = itemForPlayback
        guard let resumeTicks = originalResumeTicks(original) else { return nil }
        return (original, resumeTicks)
    }

    private func playVisibleDownloadedOriginal(authorizes: @escaping () -> Bool = { true }) -> Bool {
        guard authorizes(), let original = downloadedOriginalPlayback?.item,
              let visit = visibleOriginalVisit, let playDownloadedOriginal else { return false }
        let selected = mediaSourceID
        playDownloadedOriginal(original) {
            authorizes() && visibleOriginalVisit == visit && current.id == original.id && mediaSourceID == selected
        }
        return true
    }
    #endif

    @ViewBuilder private var mediaPlaybackAction: some View {
        if current.isPlayable {
            #if os(iOS)
            let original = downloadedOriginalPlayback
            let resumes = original.map { $0.resumeTicks > 0 } ?? (current.progress > 0)
            #else
            let resumes = current.progress > 0
            #endif
            #if os(iOS) || os(tvOS)
            let isPreparing = standaloneSongScope != nil && playbackPreparation != nil
            #else
            let isPreparing = false
            #endif
            Button {
                #if os(iOS)
                if playVisibleDownloadedOriginal() { return }
                #endif
                startPrimaryPlayback()
            } label: {
                if isPreparing {
                    ProgressView("Preparing Playback")
                } else {
                    Label(resumes ? "Resume" : "Play", systemImage: "play.fill")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isPreparing)
            .accessibilityIdentifier("detail.play")
            #if os(iOS)
            .contextMenu {
                if let original = original?.item, let playFromServer, !kidsModePolicy.enabled {
                    let title = original.type == "Episode" ? LocalizedStringKey("Play Queue from Server") : LocalizedStringKey("Play from Server")
                    Button(title, systemImage: "cloud") { playFromServer(original) }
                        .accessibilityIdentifier("detail.playFromServer")
                }
            }
            #elseif os(tvOS)
            .focused($tvPlaybackActionFocus, equals: .primary)
            #endif
        } else if playContainer != nil, let kind = containerPlaybackKind {
            Button(action: startPrimaryPlayback) {
                if playbackPreparation != nil {
                    ProgressView("Preparing Playback")
                } else {
                    Label(containerPlayTitle(kind), systemImage: "play.fill")
                }
            }
            .buttonStyle(.borderedProminent)
            #if os(iOS)
            .disabled(playbackPreparation != nil || (usesPlaylistProjection
                && (playableProjectedCount == 0 || syncPlay?.group != nil)))
            #else
            .disabled(playbackPreparation != nil)
            #endif
            .accessibilityIdentifier("detail.play-container")
            #if os(tvOS)
            .focused($tvPlaybackActionFocus, equals: .primary)
            #endif
        }
        #if os(iOS) || os(tvOS)
        if let scope = artistMusicBrowsingScope {
            Button {
                prepareArtistPlayback(in: scope)
            } label: {
                if playbackPreparation != nil {
                    ProgressView("Preparing Playback")
                } else {
                    Label("Play All", systemImage: "play.fill")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(playbackPreparation != nil)
            .accessibilityIdentifier("detail.artist.play")
            #if os(tvOS)
            .focused($tvPlaybackActionFocus, equals: .primary)
            #endif
            #if os(iOS) || os(tvOS)
            if canShuffleArtist {
                Button("Shuffle", systemImage: "shuffle") {
                    prepareArtistPlayback(in: scope, shuffle: true)
                }
                .buttonStyle(.bordered)
                .disabled(playbackPreparation != nil)
                .accessibilityIdentifier("detail.artist.shuffle")
                #if os(tvOS)
                .focused($tvPlaybackActionFocus, equals: .shuffle)
                #endif
            }
            #endif
        }
        #endif
    }

    #if os(iOS) || os(tvOS)
    private var standaloneSongScope: ContainerPlaybackPlan.MusicBrowsingScope? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard quickLookActions == nil, playContainer != nil, !kidsModePolicy.enabled, syncPlay?.group == nil,
              item.type == "Audio", current.type == "Audio", current.mediaType == "Audio", !current.isAudiobook,
              current.id.caseInsensitiveCompare(item.id) == .orderedSame,
              let session = catalog.server?.session, session.kind == .jellyfin,
              let accounts, accounts.active == session else { return nil }
        return .init(owner: session, profileRevision: accounts.activeProfileRevision)
    }

    private func prepareStandaloneSong(in scope: ContainerPlaybackPlan.MusicBrowsingScope, selected: MediaItem) {
        @MainActor func isCurrent() -> Bool {
            #if os(tvOS)
            guard !tvPlaybackIsPresented else { return false }
            #endif
            return standaloneSongScope == scope
        }

        guard playbackPreparation == nil, isCurrent(), let server = catalog.server, let playContainer else { return }

        playbackPreparation = Task {
            defer { playbackPreparation = nil }
            do {
                var fresh = try await server.item(selected.id)
                guard !Task.isCancelled, isCurrent() else { return }
                guard fresh.id.caseInsensitiveCompare(selected.id) == .orderedSame, fresh.type == selected.type else {
                    throw MediaServerError.invalidResponse
                }
                guard fresh.mediaType == "Audio", !fresh.hasChildren, !fresh.isAudiobook,
                      fresh.locationType == "FileSystem", fresh.mediaSources?.contains(where: { !$0.id.isEmpty }) == true,
                      EpisodeQueuePlanner.hasAvailableMedia(fresh) else {
                    play(selected)
                    return
                }

                let views = try? await server.page(.libraries)
                guard !Task.isCancelled, isCurrent() else { return }
                let musicIDs = Set(views?.items.filter {
                    ($0.type == "CollectionFolder" || $0.type == "UserView") && $0.collectionType?.lowercased() == "music"
                }.map(\.id) ?? [])
                let ancestry = PlaybackNavigationClient(baseURL: scope.owner.baseURL, authorization: scope.owner.authorization,
                                                       userID: scope.owner.userID, itemID: fresh.id,
                                                       sourceID: nil, serverKind: scope.owner.kind)
                let isMusic = await ancestry.isInMusicLibrary(visibleMusicLibraryIDs: musicIDs)
                guard !Task.isCancelled, isCurrent() else { return }
                guard isMusic else {
                    play(selected)
                    return
                }
                if let source = selected.preferredMediaSourceID, fresh.mediaSources?.contains(where: { $0.id == source }) == true {
                    fresh.preferredMediaSourceID = source
                    fresh.preferredTrackSelection = selected.preferredTrackSelection
                }
                #if os(tvOS)
                tvStandaloneSongScope = scope
                lastTVContainerPlaybackAction = .primary
                #endif
                playContainer(ContainerPlaybackPlan(kind: .song, first: fresh, upcoming: [],
                                                   resumeTicks: fresh.userData?.positionTicks ?? 0, musicBrowsingScope: scope))
            } catch where Task.isCancelled || !isCurrent() {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }
    #endif

    private func startPrimaryPlayback() {
        homePlaybackIntent?.cancel(for: item.id)
        guard kidsModePolicy.allows(current), kidsModePolicy.allows(.play) else { return }
        #if os(iOS)
        if usesPlaylistProjection {
            playProjectedPlaylist(.all, options: playlistBrowseOptions)
            return
        }
        #endif
        #if os(iOS) || os(tvOS)
        if let scope = standaloneSongScope {
            prepareStandaloneSong(in: scope, selected: itemForPlayback)
            return
        }
        #endif
        if current.isPlayable {
            play(itemForPlayback)
        } else if let playContainer, containerPlaybackKind != nil {
            prepareContainerPlayback(offersMusicPlaylistBrowsing: true, onReady: playContainer)
        }
    }

    private var itemForPlayback: MediaItem {
        var selected = current
        selected.preferredMediaSourceID = mediaSourceID
        if let context = primarySeriesSubtitleContext, trackSelection.audioIndex == nil, rememberedSeriesAudioIndex != nil {
            selected.jellyfinSeriesAudioStartup = JellyfinSeriesAudioChoices(data: seriesAudioChoices).startup(
                for: context.series, itemID: current.id, sourceID: context.source.sourceID
            )
            selected.preferredMediaSourceID = context.source.sourceID
        }
        if canChoosePlaybackTracks, let details = premiereSourceDetails {
            let captions = details.plexPreplayCaptions
            let plexAudio = details.plexPreplayAudio
            let isPlex = catalog.server?.session.kind == .plex
            let audio = isPlex ? plexAudio?.choices.map(\.id) ?? [] : details.audio.map(\.id)
            let subtitles = isPlex ? captions?.choices.map(\.id) ?? [] : details.subtitles.map(\.id)
            if var choices = resolvedPlaybackTrackSelection.validated(for: details.sourceID, audio: audio, subtitles: subtitles) {
                choices.plexPartID = plexAudio?.partID ?? captions?.partID
                choices.plexAudioChoice = plexAudio?.choices.first { $0.id == choices.audioIndex }
                if choices.plexAudioChoice != nil { choices.plexMultipartFiles = plexAudio?.files ?? [] }
                let plexSubtitle = captions?.choices.first { $0.id == choices.subtitles.serverIndex }
                choices.plexEmbeddedSubtitle = plexSubtitle?.isEmbedded == true ? plexSubtitle : nil
                if captions?.files.isEmpty == false, plexSubtitle?.isEmbedded == false {
                    choices.plexSidecarSubtitle = plexSubtitle
                }
                if choices.subtitles != .automatic, let captions, !captions.files.isEmpty {
                    choices.plexMultipartFiles = captions.files
                }
                #if os(iOS)
                if let context = primarySeriesSubtitleContext, explicitPrimarySubtitleScope != context.source,
                   choices.audioIndex == nil, details.container == "MP4", let index = choices.subtitles.serverIndex,
                   details.subtitles.contains(where: { $0.id == index && $0.isExternal == false
                       && $0.codec?.caseInsensitiveCompare("mov_text") == .orderedSame }) {
                    choices.prefersNativeJellyfinSeriesSubtitle = true
                }
                let nativePGSScope = explicitPrimarySubtitleScope == preplaySubtitleScope ? preplaySubtitleScope : nil
                #else
                let nativePGSScope = preplaySubtitleScope
                #endif
                if let scope = nativePGSScope, scope.sourceID == choices.sourceID, details.container == "MP4" {
                    let sidecars = details.subtitles.filter { $0.isExternal == true && $0.codec == "PGS" }
                    switch choices.subtitles {
                    case .track(let index):
                        choices.prefersNativeJellyfinExternalPGS = sidecars.contains { $0.id == index }
                    case .off:
                        choices.prefersNativeJellyfinExternalPGS = !sidecars.isEmpty
                    case .automatic:
                        break
                    }
                }
                if let scope = nativePGSScope, explicitPrimarySubtitleScope == scope,
                   scope.sourceID == choices.sourceID, details.container == "MKV" {
                    let embeddedBitmaps = details.subtitles.filter { $0.isExternal == false && $0.codec == "PGS" }
                    switch choices.subtitles {
                    case .track(let index):
                        choices.embeddedJellyfinPGS = embeddedBitmaps.first { $0.id == index }.map { .track($0) }
                    case .off:
                        if !embeddedBitmaps.isEmpty { choices.embeddedJellyfinPGS = .off }
                    case .automatic:
                        break
                    }
                }
                #if os(iOS)
                if current.type == "Episode", let context = primarySeriesSubtitleContext,
                   explicitPrimarySubtitleScope == context.source, context.source.sourceID == choices.sourceID,
                   context.source.sourceID.caseInsensitiveCompare(current.id) == .orderedSame,
                   details.container == "MP4", selected.jellyfinSeriesAudioStartup == nil,
                   case .track(let index) = choices.subtitles, let sources = current.mediaSources, sources.count == 1,
                   let source = sources.first, source.id == context.source.sourceID,
                   details.tracks.filter({ $0.id == index }).count == 1,
                   let tracks = source.subtitleStreams?.tracks.filter({ $0.id == index }), tracks.count == 1,
                   let text = tracks.first, text.jellyfinEpisodeStartupTextFormat != nil {
                    if let audioIndex = trackSelection.audioIndex, choices.audioIndex == audioIndex,
                       explicitSeriesAudioScope == context.source,
                       let audio = source.mediaInformation?.tracks.filter({ $0.id == audioIndex }), audio.count == 1 {
                        choices.jellyfinEpisodeExternalTextAudio = audio.first.flatMap(JellyfinMovieNativeAudio.init)
                    }
                    if trackSelection.audioIndex == nil || choices.jellyfinEpisodeExternalTextAudio != nil {
                        choices.jellyfinEpisodeExternalText = text
                    }
                }
                #endif
                #if os(iOS) || os(tvOS)
                if current.type == "Movie", let scope = preplaySubtitleScope, scope.sourceID == choices.sourceID,
                   scope.sourceID.caseInsensitiveCompare(current.id) == .orderedSame,
                   details.container == "MP4", !choices.prefersNativeJellyfinExternalPGS {
                    let sources = current.mediaSources?.filter { $0.id == scope.sourceID }
                    let exactSource = sources?.count == 1 ? sources?.first : nil
                    if explicitMovieAudioScope == scope, let index = choices.audioIndex,
                       choices.subtitles == .automatic || explicitPrimarySubtitleScope == scope,
                       let tracks = exactSource?.mediaInformation?.tracks.filter({ $0.id == index }), tracks.count == 1 {
                        choices.jellyfinMovieNativeAudio = tracks.first.flatMap(JellyfinMovieNativeAudio.init)
                    }
                    if explicitPrimarySubtitleScope == scope,
                       choices.audioIndex == nil || choices.jellyfinMovieNativeAudio != nil {
                        describeNativeJellyfinMovieCaption(&choices, source: exactSource, tracks: details.tracks)
                        #if os(iOS)
                        if UIDevice.current.userInterfaceIdiom == .phone, scope.session.kind == .jellyfin,
                           choices.audioIndex == nil, case .track(let index) = choices.subtitles,
                           details.tracks.filter({ $0.id == index }).count == 1 {
                            choices.jellyfinMovieWebVTT = exactSource?.subtitleStreams?.tracks.first {
                                $0.id == index && $0.isJellyfinExternalWebVTT
                            }
                        }
                        #endif
                    }
                }
                #endif
                #if os(iOS) || os(tvOS)
                if current.type == "Movie", !choices.prefersNativeJellyfinExternalPGS,
                   let scope = preplaySubtitleScope, let details = fetched,
                   choices.subtitles == .automatic || explicitPrimarySubtitleScope == scope,
                   scope.itemID == details.id, scope.sourceID == mediaSourceID, scope.sourceID == choices.sourceID,
                   scope.sourceID.caseInsensitiveCompare(scope.itemID) != .orderedSame,
                   let sources = details.mediaSources, sources.count > 1,
                   let source = sources.first(where: { $0.id == scope.sourceID }),
                   sources.filter({ $0.id == scope.sourceID }).count == 1,
                   source.mediaInformation?.container?.uppercased() == "MP4" {
                    let tracks = source.mediaInformation?.tracks ?? []
                    if let index = choices.audioIndex, explicitMovieAudioScope == scope {
                        let matches = tracks.filter { $0.id == index }
                        if matches.count == 1 {
                            choices.jellyfinMovieNativeAudio = matches.first.flatMap(JellyfinMovieNativeAudio.init)
                        }
                    }
                    if explicitPrimarySubtitleScope == scope,
                       choices.audioIndex == nil || choices.jellyfinMovieNativeAudio != nil {
                        describeNativeJellyfinMovieCaption(&choices, source: source, tracks: tracks)
                    }
                    if choices.nativeJellyfinMovieAudio != nil
                        || (choices.audioIndex == nil && choices.hasNativeJellyfinMovieCaption) {
                        choices.jellyfinAlternateMovieTracksParentID = scope.itemID
                    }
                }
                #endif
                selected.preferredMediaSourceID = choices.sourceID
                selected.preferredTrackSelection = choices
            }
        }
        return selected
    }

    #if os(iOS) || os(tvOS)
    private func describeNativeJellyfinMovieCaption(
        _ selection: inout PlaybackTrackSelection, source: MediaItem.Source?, tracks: [PlaybackInformation.Track]
    ) {
        switch selection.subtitles {
        case .off:
            selection.prefersNativeJellyfinMovieSubtitleOff = true
        case .track(let index):
            let selected = tracks.filter { $0.id == index }
            if let source, selected.count == 1 {
                selection.jellyfinExternalSubRip = source.subtitleStreams?.tracks.first {
                    $0.id == index && $0.isJellyfinExternalSubRip
                }
                selection.jellyfinMovieEmbeddedText = selected.first.flatMap(JellyfinMovieEmbeddedText.init)
            }
        case .automatic:
            break
        }
    }
    #endif

    #if os(tvOS)
    private var isJellyfinTVPlaylist: Bool {
        item.type == "Playlist" && catalog.server?.session.kind == .jellyfin
    }

    private var restoresTVContainerPlaybackFocus: Bool {
        isJellyfinTVPlaylist || containerPlaybackKind == .collection || artistMusicBrowsingScope != nil
            || (tvStandaloneSongScope != nil && standaloneSongScope == tvStandaloneSongScope)
    }

    private func playlistRowFocus(_ row: MediaItem, at index: Int) -> TVPlaybackAction {
        .playlistRow(index: index, mediaID: row.id, entryID: row.playlistEntryID)
    }

    private var restoredTVPlaybackAction: TVPlaybackAction? {
        guard let lastTVContainerPlaybackAction else { return nil }
        if lastTVContainerPlaybackAction == .shuffle, artistMusicBrowsingScope != nil, !canShuffleArtist { return .primary }
        if case .playlistRow(let index, _, _) = lastTVContainerPlaybackAction {
            guard children.indices.contains(index),
                  playlistRowFocus(children[index], at: index) == lastTVContainerPlaybackAction else { return .primary }
        }
        return lastTVContainerPlaybackAction
    }

    private func playPlaylistRow(_ item: MediaItem, at index: Int, displayed: [MediaItem]) {
        guard isJellyfinTVPlaylist, !tvPlaybackIsPresented, playbackPreparation == nil,
              let accounts, let server = catalog.server, accounts.active == server.session,
              kidsModePolicy.allows(.play), let playContainer else { return }
        let session = server.session
        let focus = playlistRowFocus(item, at: index)
        guard displayed.indices.contains(index), playlistRowFocus(displayed[index], at: index) == focus,
              ContainerPlaybackPlanner.matchesPlaylistRows(children, displayed: displayed) else { return }
        let playlist = current
        let revision = accounts.activeProfileRevision
        @MainActor func isCurrent() -> Bool {
            accounts.active == session && accounts.activeProfileRevision == revision && catalog.server?.session == session
                && current.id == playlist.id && !tvPlaybackIsPresented && kidsModePolicy.allows(.play)
        }
        playbackPreparation = Task {
            defer { playbackPreparation = nil }
            do {
                var result: ContainerPlaybackPlan?
                if let scope = editPlaylistRemovalScope, syncPlay?.group == nil,
                   displayed.allSatisfy({ $0.type == "Audio" && !$0.isAudiobook && $0.locationType == "FileSystem" }) {
                    @MainActor func musicIsCurrent() -> Bool { isCurrent() && editPlaylistRemovalScope == scope && syncPlay?.group == nil }
                    let owned = approvedPlaylistRename == scope
                    let entries = try await LibraryListsClient(server: server)
                        .ownedPrivateMusicPlaylistEntries(in: playlist, whileCurrent: musicIsCurrent)
                    try Task.checkCancellation()
                    guard musicIsCurrent() else { return }
                    if let entries {
                        guard ContainerPlaybackPlanner.matchesPlaylistRows(entries, displayed: displayed),
                              ContainerPlaybackPlanner.matchesPlaylistRows(children, displayed: displayed) else {
                            await load()
                            return
                        }
                        let owner = ContainerPlaybackPlan.MusicBrowsingScope(owner: session, profileRevision: revision)
                        result = ContainerPlaybackPlanner.playlistRow(in: entries.map(catalog.resolved), at: index,
                                                                      musicBrowsingScope: owner)
                    } else if owned {
                        await refreshPlaylistRenameAvailability()
                        return
                    }
                }
                if result == nil {
                    result = try await catalog.jellyfinPlaylistRowPlayback(for: playlist, displayed: displayed, index: index,
                                                                           policy: kidsModePolicy)
                }
                guard !Task.isCancelled, isCurrent() else { return }
                guard let result else {
                    await load()
                    return
                }
                lastTVContainerPlaybackAction = focus
                playContainer(result)
            } catch where Task.isCancelled || !isCurrent() {
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func clearCollectionPlaylistOrder() {
        collectionPlaylistLaunch = nil
        collectionPlaylistReturnRow = nil
        showsCollectionPlaylist = false
        collectionPlaylistSort = .automatic
    }

    private func prepareCollectionPlaylistRow(_ row: MediaItem, orderedIDs: [String]) async throws -> Bool {
        guard let accounts, let session = catalog.server?.session, accounts.active == session,
              kidsModePolicy.allows(.play) else { return false }
        let profileRevision = accounts.activeProfileRevision
        let collection = current
        guard let plan = try await catalog.jellyfinCollectionPlaylistPlayback(for: collection, row: row, orderedIDs: orderedIDs,
                                                                             resume: resumePlayback, policy: kidsModePolicy),
              !Task.isCancelled, showsCollectionPlaylist, current.id == collection.id,
              accounts.active == session, accounts.activeProfileRevision == profileRevision else { return false }
        collectionPlaylistLaunch = TVCollectionPlaylistLaunch(collectionID: collection.id, profileRevision: profileRevision, plan: plan)
        showsCollectionPlaylist = false
        return true
    }

    private func collectionPlaylistDismissed() {
        let launch = collectionPlaylistLaunch
        collectionPlaylistLaunch = nil
        guard let launch, let playContainer, let accounts, accounts.active == catalog.server?.session,
              accounts.activeProfileRevision == launch.profileRevision, current.id == launch.collectionID,
              kidsModePolicy.allows(.play), kidsModePolicy.allows(launch.plan.first) else {
            let returnedFromPlayback = collectionPlaylistReturnRow != nil
            collectionPlaylistReturnRow = nil
            tvPlaybackActionFocus = .playlistOrder
            if returnedFromPlayback {
                Task { @MainActor in
                    await Task.yield()
                    guard !showsCollectionPlaylist, !tvPlaybackIsPresented else { return }
                    tvPlaybackActionFocus = .playlistOrder
                }
            }
            return
        }
        collectionPlaylistReturnRow = launch.plan.first.id
        playContainer(launch.plan)
    }
    #endif

    private var offersJellyfinTVPlaylistShuffle: Bool {
        #if os(tvOS)
        isJellyfinTVPlaylist && !kidsModePolicy.enabled
        #else
        false
        #endif
    }

    private var canShuffleContainer: Bool {
        guard let kind = containerPlaybackKind, kind != .episodic else { return false }
        if playableMovieGenreCollection != nil {
            return children.filter(ContainerPlaybackPlanner.isPlayableCollectionVideo).count > 1
        }
        if kind == .collection { return children.count > 1 || (current.childCount ?? 0) > 1 }
        return (kidsModePolicy.enabled || offersJellyfinTVPlaylistShuffle) && children.count > 1
    }

    @ViewBuilder private var secondaryActionButtons: some View {
        if kidsModePolicy.enabled, current.isPlayable, current.progress > 0, kidsModePolicy.allows(.restart) {
            Button("Restart", systemImage: "restart", action: restart)
                .buttonStyle(.bordered)
        }
        if kidsModePolicy.allows(.shuffle), let playContainer, canShuffleContainer {
            Button("Shuffle", systemImage: "shuffle") { prepareContainerPlayback(shuffle: true, onReady: playContainer) }
                .buttonStyle(.bordered)
                .disabled(playbackPreparation != nil)
                #if os(tvOS)
                .focused($tvPlaybackActionFocus, equals: .shuffle)
                #endif
        }
        #if os(iOS)
        if usesPlaylistProjection {
            if kidsModePolicy.allows(.shuffle), playContainer != nil, playableProjectedCount > 1, syncPlay?.group == nil {
                Button("Shuffle", systemImage: "shuffle") { playProjectedPlaylist(.shuffle, options: playlistBrowseOptions) }
                    .buttonStyle(.bordered)
                    .disabled(playbackPreparation != nil)
                    .accessibilityIdentifier("detail.playlist.shuffle")
            }
        } else if kidsModePolicy.allows(.shuffle), let scope = privateMusicPlaylistPlaybackScope, children.count > 1 {
            let displayed = children
            Button("Shuffle", systemImage: "shuffle") { playMusicPlaylist(.shuffle, displayed: displayed, scope: scope) }
                .buttonStyle(.bordered)
                .disabled(playbackPreparation != nil)
                .accessibilityIdentifier("detail.playlist.shuffle")
        }
        #endif
        #if os(tvOS)
        if containerPlaybackKind == .collection, genreCollectionScope == nil {
            Button("Playlist Order", systemImage: "list.number") { showsCollectionPlaylist = true }
                .buttonStyle(.bordered)
                .focused($tvPlaybackActionFocus, equals: .playlistOrder)
                .accessibilityIdentifier("detail.collection-playlist")
        }
        #endif
        let favorite = current.userData?.isFavorite == true
        Button {
            mutate { try await catalog.updateFavorite(for: current) }
        } label: {
            Label(favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: favorite ? "heart.fill" : "heart")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.bordered)
        .disabled(updating)
        .accessibilityLabel(favorite ? "Remove from Favorites" : "Add to Favorites")
        .accessibilityIdentifier("detail.favorite")
        if let session = catalog.server?.session,
           TitlePersonalRating.supports(item: current, kind: session.kind, kidsMode: kidsModePolicy.enabled) {
            PersonalRatingButton(catalog: catalog, item: current, session: session)
        }
        #if os(iOS)
        if let presentation = episodeDownloadContext {
            Button {
                episodeDownloadPresentation = presentation
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Download")
            .accessibilityIdentifier("detail.episode-downloads.open")
        }
        #endif
        if kidsModePolicy.allows(.download), download != nil, current.isPlayable || current.type == "Book" {
            Button {
                if OfflineDownloadQuality.canTranscode(kind: catalog.server?.session.kind, type: current.type) {
                    choosingDownloadQuality = true
                } else {
                    downloadSelected(.original)
                }
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Download")
            .accessibilityIdentifier("detail.download")
        }
        if kidsModePolicy.allows(.editLibrary),
           current.isPlayable || canEditMetadata || artworkSession != nil || catalog.server != nil && CatalogListActions.canManage(current) {
            let played = current.userData?.played == true
            Menu {
                if kidsModePolicy.allows(.markWatched), current.isPlayable {
                    Button {
                        mutate { try await catalog.updatePlayed(for: current) }
                    } label: {
                        Label(played ? "Mark Unplayed" : "Mark Played", systemImage: played ? "circle" : "checkmark.circle")
                    }
                }
                if current.isPlayable && current.progress > 0 {
                    Button("Play from Beginning", systemImage: "restart", action: restart)
                }
                if let syncPlay, syncPlay.group != nil, current.isPlayable {
                    Button("Play Next in Group", systemImage: "text.insert") {
                        Task { await syncPlay.perform(.enqueue([current.id], mode: .next)) }
                    }
                    Button("Add to Group Queue", systemImage: "text.append") {
                        Task { await syncPlay.perform(.enqueue([current.id], mode: .append)) }
                    }
                }
                if canEditMetadata {
                    Button("Edit Metadata", systemImage: "square.and.pencil") { editingMetadata = true }
                }
                if artworkSession != nil {
                    Button("Edit Artwork", systemImage: "photo.on.rectangle", action: beginArtworkEditing)
                }
                if catalog.server != nil {
                    if let kind = LibraryListKind(item: current) {
                        Button("Edit \(kind.singular)", systemImage: "square.and.pencil") { editingList = .edit }
                        #if os(iOS) || os(tvOS)
                        if let scope = playlistRenameScope, approvedPlaylistRename == scope {
                            Button("Rename Playlist", systemImage: "pencil") {
                                guard playlistRenameScope == scope, approvedPlaylistRename == scope else { return }
                                renamingPlaylist = PlaylistRenameSelection(playlist: current, scope: scope)
                            }
                            .accessibilityIdentifier("detail.playlist.rename")
                        }
                        #endif
                    } else if CatalogListActions.canManage(current) {
                        Button("Add to Playlist", systemImage: "music.note.list") { addingToList = .playlist }
                        Button("Add to Collection", systemImage: "rectangle.stack") { addingToList = .collection }
                    }
                }
            } label: {
                Label("More Actions", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("detail.moreActions")
            #if os(tvOS)
            .focused($tvPlaybackActionFocus, equals: .moreActions)
            #endif
        }
    }

    private func restart() {
        var restarting = itemForPlayback
        restarting.userData?.positionTicks = 0
        play(restarting)
    }

    private var usesJellyfinPersonFilmography: Bool {
        #if os(iOS) || os(tvOS)
        personFilmographyScope != nil
        #else
        false
        #endif
    }

    private var tvPersonAccountChanged: Bool {
        #if os(tvOS)
        tvPersonOpenedScope != nil && personFilmographyScope == nil
        #else
        false
        #endif
    }

    #if os(iOS) || os(tvOS)
    private struct PersonFilmographyScope: Equatable {
        let session: ServerSession
        let profileRevision: UUID
        let personID: String
    }

    #if os(iOS)
    private struct PersonSortSyncPresentation: Identifiable {
        let id = UUID()
        let scope: PersonFilmographyScope
    }
    #endif

    private struct PersonFilmographyLoad: Equatable {
        let itemID: String
        let scope: PersonFilmographyScope?
        let retry: Int
    }

    private var personFilmographyScope: PersonFilmographyScope? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard item.type == "Person", !item.id.isEmpty, !kidsModePolicy.enabled,
              let owner = catalog.server?.session, owner.kind == .jellyfin, !owner.token.isEmpty,
              let accounts, !accounts.kidsMode.isEnabled, accounts.active == owner else { return nil }
        let scope = PersonFilmographyScope(session: owner, profileRevision: accounts.activeProfileRevision, personID: item.id)
        #if os(tvOS)
        if let tvPersonOpenedScope, tvPersonOpenedScope != scope { return nil }
        #endif
        return scope
    }

    private func loadPersonFilmography(_ scope: PersonFilmographyScope) async {
        guard !Task.isCancelled, scope == personFilmographyScope, personFilmography?.scope != scope,
              let server = catalog.server else { return }
        failedPersonFilmography = nil
        do {
            let person = try await loadCatalogDetails()
            guard !Task.isCancelled, scope == personFilmographyScope else { return }
            guard person.type == "Person", person.id.caseInsensitiveCompare(scope.personID) == .orderedSame else {
                throw MediaServerError.invalidResponse
            }
            let request = try server.request(path: ["Users", scope.session.userID, "Items"], query: [
                URLQueryItem(name: "PersonIds", value: person.id),
                URLQueryItem(name: "IncludeItemTypes", value: JellyfinPersonFilmography.itemTypes.joined(separator: ",")),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "SortBy", value: "PremiereDate"),
                URLQueryItem(name: "SortOrder", value: "Descending"),
                URLQueryItem(name: "Limit", value: String(JellyfinPersonFilmography.limit)),
                URLQueryItem(name: "Fields", value: "Overview,Genres,People,SeriesId"),
            ])
            let page = try JSONDecoder().decode(MediaPage.self, from: await server.send(request))
            guard !Task.isCancelled, scope == personFilmographyScope else { return }
            let snapshot = JellyfinPersonFilmography(items: kidsModePolicy.visibleItems(page.items), personID: scope.personID)
            personFilmography = (scope, person, snapshot)
        } catch where !Task.isCancelled && scope == personFilmographyScope {
            failedPersonFilmography = scope
        } catch {}
    }

    @ViewBuilder
    private var personFilmographyContent: some View {
        if let scope = personFilmographyScope, let filmography = personFilmography, filmography.scope == scope {
            personCredits(filmography.snapshot, scope: scope)
        } else if let scope = personFilmographyScope, failedPersonFilmography == scope {
            Button("Try Again", systemImage: "arrow.clockwise") { retryPersonFilmography += 1 }
                #if os(tvOS)
                .buttonStyle(.bordered)
                #endif
                .padding(.horizontal, CatalogLayout.inset)
        } else {
            ProgressView("Loading Titles")
                .padding(.horizontal, CatalogLayout.inset)
        }
    }

    private func personCreditSort(for scope: PersonFilmographyScope) -> PersonFilmographySortPreferences.Order {
        guard personFilmographyScope == scope else { return .alphabetical }
        return PersonFilmographySortPreferences(data: personCreditSortData).order(for: scope.session)
    }

    private func selectPersonCreditSort(_ order: PersonFilmographySortPreferences.Order, scope: PersonFilmographyScope) {
        guard personFilmographyScope == scope else { return }
        var preferences = PersonFilmographySortPreferences(data: personCreditSortData)
        guard order != preferences.order(for: scope.session) else { return }
        #if os(tvOS)
        tvReturningPersonCredit = nil
        #endif
        preferences.set(order, for: scope.session)
        personCreditSortData = preferences.data
    }

    @ViewBuilder
    private func personCredits(_ filmography: JellyfinPersonFilmography, scope: PersonFilmographyScope) -> some View {
        let categories = filmography.categories
        if let first = categories.first {
            let category = categories.contains(personCreditType) ? personCreditType : first
            let order = personCreditSort(for: scope)
            let credits = filmography.credits(in: category, orderedBy: order)
            #if os(tvOS)
            tvPersonCredits(credits, category: category, categories: categories, order: order, scope: scope)
            #else
            let sort = Binding(get: { personCreditSort(for: scope) }, set: { selectPersonCreditSort($0, scope: scope) })
            let selection = Binding(
                get: { category }, set: { personCreditType = $0 }
            )
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    if categories.count > 1 {
                        Picker("Filmography", selection: selection) {
                            ForEach(categories) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityIdentifier("detail.person.creditType")
                    } else {
                        Text(category.title)
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                    }
                    Spacer()
                    Menu("Sort By", systemImage: "arrow.up.arrow.down") {
                        Picker("Sort By", selection: sort) {
                            ForEach(PersonFilmographySortPreferences.Order.allCases) { order in
                                Text(order.title).tag(order)
                            }
                        }
                        Divider()
                        Button("People Sort Sync", systemImage: "arrow.triangle.2.circlepath") {
                            guard personFilmographyScope == scope else { return }
                            personSortSyncPresentation = PersonSortSyncPresentation(scope: scope)
                        }
                        .accessibilityIdentifier("detail.person.sortSync")
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("detail.person.creditSort")
                }
                .padding(.horizontal, CatalogLayout.inset)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                        ForEach(credits) { credit in
                            MediaTile(catalog: catalog, item: credit.item,
                                      accessibilityID: "detail.person.credit.\(credit.id)", subtitle: credit.role) { selected in
                                guard personFilmographyScope == scope, kidsModePolicy.allows(selected) else { return }
                                open(selected)
                            }
                            .frame(width: CatalogLayout.posterWidth(sizeClass))
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, CatalogLayout.inset)
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
                .id(category.rawValue + order.rawValue)
            }
            #endif
        } else {
            ContentUnavailableView("No Titles", systemImage: "film")
                .padding(.horizontal, CatalogLayout.inset)
        }
    }
    #endif

    #if os(tvOS)
    private enum TVPersonFocus: Hashable {
        case category(JellyfinPersonFilmography.Category)
        case sort
        case credit(String)
    }

    private struct TVPersonCreditReturn {
        let scope: PersonFilmographyScope
        let category: JellyfinPersonFilmography.Category
        let creditID: String
    }

    private struct TVPersonSortImport: Equatable {
        let id = UUID()
        let scope: PersonFilmographyScope
        let previous: PersonFilmographySortPreferences.Order
    }

    private func importTVPersonSort(_ request: TVPersonSortImport) async {
        let scope = request.scope
        func isCurrent() -> Bool {
            !Task.isCancelled && tvPersonSortImport == request
                && personFilmographyScope == scope && personFilmography?.scope == scope
                && personCreditSort(for: scope) == request.previous
        }
        defer { if tvPersonSortImport == request { tvPersonSortImport = nil } }
        guard isCurrent() else { return }
        let client = MoonbasePeopleSortClient(server: MediaServer(session: scope.session))
        do {
            let available = try await client.supportsSync(whileCurrent: isCurrent)
            guard isCurrent() else { return }
            guard available else {
                tvPersonSortNotice = (scope, "Moonbase People sort sync is unavailable.")
                return
            }
            let order = try await client.verifiedOrder(for: .tv, whileCurrent: isCurrent)
            guard isCurrent() else { return }
            guard let order else {
                tvPersonSortNotice = (scope, "Moonbase has no People sort for this TV profile.")
                return
            }
            if order != request.previous {
                let focus = tvPersonFocus
                selectPersonCreditSort(order, scope: scope)
                let categories = personFilmography?.snapshot.categories ?? []
                let category = categories.contains(personCreditType) ? personCreditType : categories.first
                if case let .credit(id) = focus, let category {
                    tvReturningPersonCredit = .init(scope: scope, category: category, creditID: id)
                }
            }
            tvPersonSortNotice = (scope, "People sort imported from Moonbase.")
        } catch where isCurrent() {
            tvPersonSortNotice = (scope, "Couldn’t import the Moonbase People sort.")
        } catch {}
    }

    private func tvPersonCredits(_ credits: [JellyfinPersonFilmography.Credit],
                                 category: JellyfinPersonFilmography.Category,
                                 categories: [JellyfinPersonFilmography.Category],
                                 order: PersonFilmographySortPreferences.Order,
                                 scope: PersonFilmographyScope) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                if categories.count > 1 {
                    ForEach(categories) { option in
                        Button {
                            guard personFilmographyScope == scope else { return }
                            tvReturningPersonCredit = nil
                            personCreditType = option
                        } label: {
                            Text(option.title)
                                .fontWeight(category == option ? .semibold : .regular)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityAddTraits(category == option ? .isSelected : [])
                        .accessibilityIdentifier("detail.person.category.\(option.rawValue)")
                        .focused($tvPersonFocus, equals: .category(option))
                    }
                } else {
                    Text(category.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                }
                Menu {
                    ForEach(PersonFilmographySortPreferences.Order.allCases) { option in
                        Button {
                            tvPersonSortImport = nil
                            tvPersonSortNotice = nil
                            selectPersonCreditSort(option, scope: scope)
                        } label: {
                            if option == order {
                                Label { Text(option.title) } icon: { Image(systemName: "checkmark") }
                            } else {
                                Text(option.title)
                            }
                        }
                    }
                    Button("Import Moonbase People Sort", systemImage: "arrow.down") {
                        guard personFilmographyScope == scope, tvPersonSortImport == nil else { return }
                        tvPersonSortNotice = nil
                        tvPersonSortImport = .init(scope: scope, previous: order)
                    }
                    .disabled(tvPersonSortImport != nil)
                } label: {
                    Label("Sort By", systemImage: "arrow.up.arrow.down")
                }
                .accessibilityValue(Text(order.title))
                .accessibilityIdentifier("detail.person.creditSort")
                .focused($tvPersonFocus, equals: .sort)
            }
            .padding(.horizontal, CatalogLayout.inset)
            .focusSection()

            if tvPersonSortImport?.scope == scope {
                ProgressView("Importing People Sort")
                    .padding(.horizontal, CatalogLayout.inset)
            } else if let notice = tvPersonSortNotice, notice.scope == scope {
                Text(notice.message)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, CatalogLayout.inset)
                    .accessibilityIdentifier("detail.person.sortSync.status")
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                        ForEach(credits) { credit in
                            MediaTile(catalog: catalog, item: credit.item, wide: category == .guestAppearances,
                                      boundsArtworkInteraction: true,
                                      accessibilityID: "detail.person.credit.\(credit.id)", subtitle: credit.role) { selected in
                                guard personFilmographyScope == scope, kidsModePolicy.allows(selected),
                                      selected.id == credit.id else { return }
                                tvReturningPersonCredit = .init(scope: scope, category: category, creditID: credit.id)
                                open(selected)
                            }
                            .frame(width: CatalogLayout.posterWidth(sizeClass))
                            .focused($tvPersonFocus, equals: .credit(credit.id))
                            .id(credit.id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, CatalogLayout.inset)
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
                .focusSection()
                .id(category.rawValue + order.rawValue)
                .task {
                    guard let returning = tvReturningPersonCredit, returning.scope == scope,
                          returning.category == category, credits.contains(where: { $0.id == returning.creditID }) else { return }
                    await Task.yield()
                    guard !Task.isCancelled, personFilmographyScope == scope else { return }
                    proxy.scrollTo(returning.creditID, anchor: .center)
                    await Task.yield()
                    guard !Task.isCancelled, personFilmographyScope == scope else { return }
                    tvPersonFocus = .credit(returning.creditID)
                    tvReturningPersonCredit = nil
                }
            }
        }
    }
    #endif

    @ViewBuilder private var childSection: some View {
        #if os(iOS) || os(tvOS)
        if usesJellyfinPersonFilmography {
            personFilmographyContent
        } else {
            ordinaryChildSection
        }
        #else
        ordinaryChildSection
        #endif
    }

    @ViewBuilder private var ordinaryChildSection: some View {
        let heading = switch current.type {
        case "Series": "Seasons"
        case "Season": "Episodes"
        case "MusicAlbum": "Tracks"
        case "MusicArtist": "Albums"
        case "Person": "Appearances"
        default: "Titles"
        }
        if loadingChildren && children.isEmpty {
            ProgressView("Loading \(heading)")
                .padding(.horizontal, CatalogLayout.inset)
        } else if children.isEmpty {
            Text("No \(heading.lowercased()) found.")
                .foregroundStyle(.secondary)
                .padding(.horizontal, CatalogLayout.inset)
        } else if current.type == "MusicAlbum" {
            VStack(alignment: .leading, spacing: 6) {
                Text(heading).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                ForEach(children) { track in
                    Button {
                        if let playContainer, let plan = ContainerPlaybackPlanner.plan(
                            for: current, entries: children.map(catalog.resolved), resume: false, startingAt: track.id
                        ) {
                            playContainer(plan)
                        } else {
                            play(catalog.resolved(track))
                        }
                    } label: {
                        HStack {
                            if let number = track.indexNumber { Text(String(number)).monospacedDigit().foregroundStyle(.secondary) }
                            Text(track.name)
                            Spacer()
                            Image(systemName: "play.fill").accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, CatalogLayout.inset)
        } else if current.type == "Playlist" {
            let scope = playlistRemovalScope
            let uniqueEntryIDs = scope == nil ? [] : PlaylistEntryRemoval.uniqueEntryIDs(in: children)
            #if os(iOS)
            let ordinals = usesPlaylistProjection ? projectedPlaylistOrdinals : Array(children.indices)
            #else
            let ordinals = Array(children.indices)
            #endif
            LazyVStack(alignment: .leading, spacing: 10) {
                Text(heading).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                #if os(iOS)
                playlistBrowseControls(count: ordinals.count)
                if usesPlaylistProjection && ordinals.isEmpty {
                    if currentPlaylistBrowse != nil {
                        ContentUnavailableView("No Matching Playlist Items", systemImage: "line.3.horizontal.decrease.circle")
                    } else if checkedPlaylistBrowse == playlistMovePreview {
                        ContentUnavailableView("Playlist View Unavailable", systemImage: "music.note.list")
                    } else {
                        ProgressView()
                    }
                }
                #endif
                ForEach(Array(ordinals.enumerated()), id: \.element) { index, ordinal in
                    let child = children[ordinal]
                    if let scope, let removal = PlaylistEntryRemoval(scope: scope, playlist: current, entry: child),
                       uniqueEntryIDs.contains(removal.entryID) {
                        HStack {
                            playlistRowButton(child, at: index, ordinal: ordinal)
                            Menu("Manage \(child.name)", systemImage: "ellipsis.circle") {
                                #if os(iOS)
                                playlistRowMoveActions(at: index)
                                #endif
                                Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) {
                                    pendingPlaylistRemoval = removal
                                }
                            }
                            .buttonStyle(.bordered)
                            .labelStyle(.iconOnly)
                            .disabled(updating)
                            .accessibilityIdentifier("detail.playlist.entry.actions.\(removal.entryID)")
                        }
                    } else {
                        playlistRowButton(child, at: index, ordinal: ordinal)
                    }
                }
            }
            .padding(.horizontal, CatalogLayout.inset)
            .confirmationDialog("Remove from Playlist", isPresented: Binding(
                get: { pendingPlaylistRemoval != nil }, set: { if !$0 { pendingPlaylistRemoval = nil } }
            ), titleVisibility: .visible, presenting: pendingPlaylistRemoval) { removal in
                Button("Remove", role: .destructive) { removePlaylistEntry(removal) }
                Button("Cancel", role: .cancel) {}
            } message: { removal in
                Text("Remove \(removal.entry.name) from \(removal.playlistName)?")
            }
        } else if current.type == "Season" {
            episodeShelf(children.map(withSeasonContext))
        } else if containerPlaybackKind == .collection {
            collectionMemberShelf(heading)
        } else {
            shelf(heading, items: children)
            #if os(iOS)
            if current.type == "BoxSet" { missingBoxSetMoviesShelf }
            #endif
        }
    }

    @ViewBuilder
    private func playlistRowButton(_ child: MediaItem, at index: Int, ordinal: Int) -> some View {
        #if os(tvOS)
        if isJellyfinTVPlaylist, playContainer != nil, kidsModePolicy.allows(.play),
           ContainerPlaybackPlanner.isPlayablePlaylistEntry(child) {
            let displayed = children
            Button {
                playPlaylistRow(child, at: index, displayed: displayed)
            } label: {
                Label(child.name, systemImage: "play.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .focused($tvPlaybackActionFocus, equals: playlistRowFocus(child, at: index))
            .accessibilityIdentifier("detail.playlist.track.\(index)")
            .contextMenu {
                Button("Play", systemImage: "play.fill") { playPlaylistRow(child, at: index, displayed: displayed) }
                Button("View Details", systemImage: "info.circle") { open(catalog.resolved(child)) }
            }
        } else {
            playlistTitleButton(child)
        }
        #elseif os(iOS)
        let title = playlistTitleButton(child).accessibilityIdentifier("detail.playlist.track.\(index)")
        if usesPlaylistProjection, let preview = currentPlaylistBrowse?.preview, playContainer != nil, syncPlay?.group == nil,
           kidsModePolicy.allows(.play), isPlayableProjectedEntry(child) {
            let options = playlistBrowseOptions
            title.contextMenu {
                Button("Play", systemImage: "play.fill") {
                    playProjectedPlaylist(.row(ordinal, preview), options: options)
                }
                .disabled(playbackPreparation != nil)
                .accessibilityIdentifier("detail.playlist.track.play")
            }
        } else if !usesPlaylistProjection, let scope = privateMusicPlaylistPlaybackScope {
            let displayed = children
            title.contextMenu {
                Button("Play", systemImage: "play.fill") {
                    playMusicPlaylist(.row(index), displayed: displayed, scope: scope)
                }
                .disabled(playbackPreparation != nil)
                .accessibilityIdentifier("detail.playlist.track.play")
            }
        } else {
            title
        }
        #else
        playlistTitleButton(child)
        #endif
    }

    #if os(iOS)
    @ViewBuilder private func playlistBrowseControls(count: Int) -> some View {
        if currentPlaylistBrowse != nil || usesPlaylistProjection {
            HStack {
                Button("Sort", systemImage: "arrow.up.arrow.down") { playlistBrowsePanel = .sort }
                    .accessibilityValue(Text(playlistBrowseOptions.sort.title))
                    .accessibilityIdentifier("detail.playlist.sort")
                    .disabled(currentPlaylistBrowse == nil)
                Button("Filter", systemImage: "line.3.horizontal.decrease") { playlistBrowsePanel = .filter }
                    .accessibilityIdentifier("detail.playlist.filter")
                    .disabled(currentPlaylistBrowse == nil)
                if offersPlaylistDrag {
                    Button("Reorder", systemImage: "line.3.horizontal") {
                        guard offersPlaylistDrag else { return }
                        editingList = .reorder
                    }
                    .disabled(updating)
                    .accessibilityIdentifier("detail.playlist.reorder")
                }
                if usesPlaylistProjection {
                    Button("Reset", systemImage: "arrow.counterclockwise") { playlistBrowseOptions = .init() }
                        .accessibilityIdentifier("detail.playlist.reset")
                }
            }
            .buttonStyle(.bordered)
            if playlistBrowseOptions.hasFilters, currentPlaylistBrowse != nil {
                Text("\(count) of \(children.count)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("detail.playlist.count")
            }
        }
    }

    private func refreshPlaylistBrowse() async {
        guard let preview = playlistMovePreview else {
            approvedPlaylistMove = nil
            verifiedPlaylistBrowse = nil
            checkedPlaylistBrowse = nil
            return
        }
        guard currentPlaylistBrowse == nil, let server = catalog.server else { return }
        let entries = try? await LibraryListsClient(server: server).ownedPrivatePlaylistBrowseEntries(in: current) {
            playlistMovePreview == preview
        }
        guard !Task.isCancelled, playlistMovePreview == preview else { return }
        checkedPlaylistBrowse = preview
        guard let entries, ContainerPlaybackPlanner.matchesPlaylistRows(entries, displayed: children) else {
            approvedPlaylistMove = nil
            verifiedPlaylistBrowse = nil
            return
        }
        approvedPlaylistMove = preview
        verifiedPlaylistBrowse = PlaylistBrowseSnapshot(preview: preview, entries: entries)
    }

    @ViewBuilder private func playlistRowMoveActions(at index: Int) -> some View {
        if permitsUnfilteredPlaylistMoves, let preview = playlistMovePreview {
            let displayed = children
            if let move = PlaylistEntryMove(entries: displayed, from: index, to: index - 1) {
                Button("Move Up", systemImage: "arrow.up") {
                    movePlaylistRow(from: index, to: move.index, displayed: displayed, preview: preview)
                }
                .disabled(approvedPlaylistMove != preview)
            }
            if let move = PlaylistEntryMove(entries: displayed, from: index, to: index + 1) {
                Button("Move Down", systemImage: "arrow.down") {
                    movePlaylistRow(from: index, to: move.index, displayed: displayed, preview: preview)
                }
                .disabled(approvedPlaylistMove != preview)
            }
        }
    }

    private func movePlaylistRow(from source: Int, to destination: Int, displayed: [MediaItem], preview: PlaylistMovePreview) {
        mutate {
            func isCurrent() -> Bool { permitsUnfilteredPlaylistMoves && playlistMovePreview == preview }
            guard approvedPlaylistMove == preview, isCurrent(), let server = catalog.server else { return }
            approvedPlaylistMove = nil
            let updated = try await LibraryListsClient(server: server).moveOwnedPlaylistEntry(
                from: source, to: destination, in: current, visible: displayed, whileCurrent: isCurrent
            )
            guard isCurrent() else { return }
            children = updated
            approvedPlaylistMove = playlistMovePreview
        }
    }

    private enum ProjectedPlaylistAction {
        case all, shuffle, row(Int, PlaylistMovePreview)
    }

    private func isPlayableProjectedEntry(_ entry: MediaItem) -> Bool {
        ContainerPlaybackPlanner.isPlayablePlaylistEntry(entry) && !entry.hasChildren && EpisodeQueuePlanner.hasAvailableMedia(entry)
    }

    private func playProjectedPlaylist(_ action: ProjectedPlaylistAction, options: JellyfinPlaylistBrowseOptions) {
        guard !options.isOriginalOrder, playbackPreparation == nil, let snapshot = currentPlaylistBrowse,
              let playContainer, let server = catalog.server, server.session == snapshot.preview.scope.session else { return }
        let sourceOrdinal: Int?
        let shuffles: Bool
        switch action {
        case .all:
            sourceOrdinal = nil
            shuffles = false
        case .shuffle:
            sourceOrdinal = nil
            shuffles = true
        case .row(let ordinal, let preview):
            guard snapshot.preview == preview else { return }
            sourceOrdinal = ordinal
            shuffles = false
        }
        let preview = snapshot.preview
        let playlist = current
        @MainActor func isCurrent() -> Bool {
            visiblePlaylistVisit == preview.visit && playlistRenameScope == preview.scope && playlistBrowseOptions == options
                && accounts?.kidsMode.isEnabled == false && syncPlay?.group == nil && kidsModePolicy.allows(.play)
                && (!shuffles || kidsModePolicy.allows(.shuffle))
        }
        guard isCurrent(), playableProjectedCount > (shuffles ? 1 : 0) else { return }
        let displayed = options.displayedOrdinals(in: snapshot.entries)
        playbackPreparation = Task {
            defer { playbackPreparation = nil }
            do {
                let fresh = try await LibraryListsClient(server: server).ownedPrivatePlaylistBrowseEntries(in: playlist,
                                                                                                          includesPlaybackSources: true,
                                                                                                          whileCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                guard let fresh, playlistMovePreview == preview,
                      ContainerPlaybackPlanner.matchesPlaylistRows(fresh, displayed: snapshot.entries),
                      options.displayedOrdinals(in: fresh) == displayed else {
                    verifiedPlaylistBrowse = nil
                    await load()
                    if playlistMovePreview == preview { await refreshPlaylistBrowse() }
                    throw MediaServerError.invalidResponse
                }
                var playable = displayed.filter { isPlayableProjectedEntry(fresh[$0]) && kidsModePolicy.allows(fresh[$0]) }
                if shuffles {
                    guard playable.count > 1 else { throw MediaServerError.invalidResponse }
                    playable.shuffle()
                }
                let index = sourceOrdinal.flatMap { playable.firstIndex(of: $0) } ?? (sourceOrdinal == nil ? 0 : -1)
                let entries = playable.map { fresh[$0] }
                let music = entries.allSatisfy { $0.type == "Audio" && $0.mediaType == "Audio" && !$0.isAudiobook
                    && $0.locationType == "FileSystem" && $0.mediaSources?.contains(where: { !$0.id.isEmpty }) == true }
                let owner = music ? ContainerPlaybackPlan.MusicBrowsingScope(owner: preview.scope.session,
                                                                            profileRevision: preview.scope.profileRevision) : nil
                guard let plan = ContainerPlaybackPlanner.playlistRow(in: entries, at: index, musicBrowsingScope: owner) else {
                    throw MediaServerError.invalidResponse
                }
                playContainer(plan)
            } catch where Task.isCancelled || !isCurrent() {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private enum MusicPlaylistAction {
        case row(Int)
        case shuffle
    }

    private var privateMusicPlaylistPlaybackScope: PlaylistEntryRemoval.Scope? {
        // The existing rename preflight establishes private ownership. Play still checks again on selection.
        guard let scope = playlistRemovalScope, approvedPlaylistRename == scope, playContainer != nil,
              kidsModePolicy.allows(.play), syncPlay?.group == nil, !children.isEmpty,
              children.allSatisfy({ $0.type == "Audio" && !$0.isAudiobook }) else { return nil }
        return scope
    }

    private func playMusicPlaylist(_ action: MusicPlaylistAction, displayed: [MediaItem], scope: PlaylistEntryRemoval.Scope) {
        let index: Int
        let shuffles: Bool
        switch action {
        case .row(let selectedIndex):
            index = selectedIndex
            shuffles = false
        case .shuffle:
            index = 0
            shuffles = true
        }
        @MainActor func isCurrent() -> Bool {
            privateMusicPlaylistPlaybackScope == scope && (!shuffles || kidsModePolicy.allows(.shuffle))
        }
        guard playbackPreparation == nil, displayed.indices.contains(index), !shuffles || displayed.count > 1, isCurrent(),
              let playContainer, let server = catalog.server, server.session == scope.session else { return }
        let playlist = current
        playbackPreparation = Task {
            defer { playbackPreparation = nil }
            do {
                guard let entries = try await verifiedMusicPlaylistRows(in: playlist, displayed: displayed, server: server,
                                                                       whileCurrent: isCurrent) else {
                    throw MediaServerError.invalidResponse
                }
                guard isCurrent() else { return }
                let owner = ContainerPlaybackPlan.MusicBrowsingScope(owner: scope.session, profileRevision: scope.profileRevision)
                let queue = entries.map(catalog.resolved)
                guard let plan = ContainerPlaybackPlanner.playlistRow(in: shuffles ? queue.shuffled() : queue, at: index,
                                                                      musicBrowsingScope: owner) else { return }
                playContainer(plan)
            } catch where Task.isCancelled || !isCurrent() {
                return
            } catch {
                message = error.localizedDescription
            }
        }
    }
    #endif

    #if os(iOS) || os(tvOS)
    @MainActor
    private func verifiedMusicPlaylistRows(in playlist: MediaItem, displayed: [MediaItem], server: MediaServer,
                                           whileCurrent: @MainActor () -> Bool) async throws -> [MediaItem]? {
        let entries = try await LibraryListsClient(server: server)
            .ownedPrivateMusicPlaylistEntries(in: playlist, whileCurrent: whileCurrent)
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        guard let entries else { return nil }
        guard ContainerPlaybackPlanner.matchesPlaylistRows(entries, displayed: displayed),
              ContainerPlaybackPlanner.matchesPlaylistRows(children, displayed: displayed) else {
            await load()
            throw MediaServerError.invalidResponse
        }
        return entries
    }
    #endif

    private func playlistTitleButton(_ child: MediaItem) -> some View {
        Button {
            open(catalog.resolved(child))
        } label: {
            Label(child.name, systemImage: child.artworkSymbol)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bordered)
    }

    private func withSeasonContext(_ child: MediaItem) -> MediaItem {
        guard current.type == "Season", let season = current.indexNumber, season > 0,
              child.type == "Episode", child.parentIndexNumber == 0 else { return child }
        var episode = child
        episode.seasonContextID = current.id
        episode.seasonContextNumber = season
        return episode
    }

    private func containerPlayTitle(_ kind: ContainerPlaybackPlan.Kind) -> LocalizedStringKey {
        #if os(tvOS)
        if kind == .collection, genreCollectionScope == nil {
            return resumePlayback && collectionOffersResume ? "Resume" : "Play"
        }
        #endif
        guard kind == .episodic || playableMovieGenreCollection != nil else { return "Play All" }
        let canResume = children.contains { $0.userData?.played != true && ($0.userData?.positionTicks ?? 0) > 0 }
        return resumePlayback && canResume ? "Resume" : "Play"
    }

    @discardableResult
    private func prepareContainerPlayback(shuffle: Bool = false, startingAtCollectionMember member: MediaItem? = nil,
                                          offersMusicPlaylistBrowsing: Bool = false,
                                          onReady: @escaping (ContainerPlaybackPlan) -> Void) -> Bool {
        guard playbackPreparation == nil else { return false }
        #if os(tvOS)
        if restoresTVContainerPlaybackFocus { lastTVContainerPlaybackAction = shuffle ? .shuffle : .primary }
        let collectionSort = member == nil && !shuffle ? collectionPlaylistSort : .automatic
        #else
        let collectionSort: JellyfinCollectionPlaylistSort = .automatic
        #endif
        let startsAtFirstEntry = shuffle && (offersJellyfinTVPlaylistShuffle || containerPlaybackKind == .collection)
        let container = current
        let loadedChildren = children
        let profileRevision = accounts?.activeProfileRevision
        let collectionScope = genreCollectionScope
        playbackPreparation = Task {
            defer { playbackPreparation = nil }
            do {
                #if os(tvOS)
                if shuffle, offersJellyfinTVPlaylistShuffle, let scope = editPlaylistRemovalScope,
                   let server = catalog.server, server.session == scope.session, syncPlay?.group == nil,
                   loadedChildren.count > 1, loadedChildren.allSatisfy({
                       $0.type == "Audio" && !$0.isAudiobook && $0.locationType == "FileSystem"
                   }) {
                    @MainActor func shuffleIsCurrent() -> Bool {
                        editPlaylistRemovalScope == scope && !tvPlaybackIsPresented && syncPlay?.group == nil
                            && kidsModePolicy.allows(.play) && kidsModePolicy.allows(.shuffle)
                    }
                    let owned = approvedPlaylistRename == scope
                    do {
                        let entries = try await verifiedMusicPlaylistRows(in: container, displayed: loadedChildren, server: server,
                                                                          whileCurrent: shuffleIsCurrent)
                        guard shuffleIsCurrent() else { return }
                        if let entries {
                            let owner = ContainerPlaybackPlan.MusicBrowsingScope(owner: scope.session, profileRevision: scope.profileRevision)
                            let queue = entries.map(catalog.resolved).shuffled()
                            if let plan = ContainerPlaybackPlanner.playlistRow(in: queue, at: 0, musicBrowsingScope: owner) {
                                onReady(plan)
                            }
                            return
                        }
                        if owned {
                            await refreshPlaylistRenameAvailability()
                            throw MediaServerError.invalidResponse
                        }
                    } catch where !shuffleIsCurrent() {
                        return
                    }
                }
                #endif
                #if os(iOS) || os(tvOS)
                #if os(iOS)
                let supportsMusicPlaylistBrowsing = UIDevice.current.userInterfaceIdiom == .phone
                #else
                let supportsMusicPlaylistBrowsing = true
                #endif
                if offersMusicPlaylistBrowsing, supportsMusicPlaylistBrowsing, container.type == "Playlist",
                   loadedChildren.allSatisfy({ $0.type == "Audio" && !$0.isAudiobook }),
                   let accounts, let profileRevision, let server = catalog.server, server.session.kind == .jellyfin,
                   !kidsModePolicy.enabled, syncPlay?.group == nil {
                    @MainActor func scopeIsCurrent() -> Bool {
                        accounts.active == server.session && accounts.activeProfileRevision == profileRevision
                            && catalog.server?.session == server.session && current.id == container.id
                            && !kidsModePolicy.enabled && kidsModePolicy.allows(.play) && syncPlay?.group == nil
                    }
                    guard scopeIsCurrent() else { return }
                    let authorized = try? await LibraryListsClient(server: server)
                        .ownedPrivateMusicPlaylistEntries(in: container, whileCurrent: scopeIsCurrent)
                    try Task.checkCancellation()
                    guard scopeIsCurrent() else { return }
                    if let authorized {
                        let entries = authorized.map(catalog.resolved)
                        if let plan = ContainerPlaybackPlanner.plan(for: container, entries: entries, resume: resumePlayback) {
                            let start = entries.count - plan.upcoming.count - 1
                            let scope = ContainerPlaybackPlan.MusicBrowsingScope(owner: server.session, profileRevision: profileRevision)
                            onReady(ContainerPlaybackPlan(kind: .playlist, first: plan.first, preceding: Array(entries.prefix(start)),
                                                          upcoming: plan.upcoming, resumeTicks: plan.resumeTicks,
                                                          musicBrowsingScope: scope))
                            return
                        }
                    }
                }
                #endif
                let plan: ContainerPlaybackPlan?
                if let collectionScope {
                    guard collectionScope == playableMovieGenreCollection, member == nil,
                          let server = catalog.server else { return }
                    let fresh = try await server.item(collectionScope.collectionID)
                    try Task.checkCancellation()
                    guard authorizesGenreCollection(collectionScope) else { return }
                    guard fresh.id == collectionScope.collectionID, fresh.type == "BoxSet" else {
                        throw MediaServerError.invalidResponse
                    }
                    let browser = GenreBrowser(server: server)
                    let request = try browser.movieCollectionPlaybackRequest(collectionID: fresh.id, genre: collectionScope.genre)
                    let page = try JSONDecoder().decode(MediaPage.self, from: await server.send(request))
                    try Task.checkCancellation()
                    guard authorizesGenreCollection(collectionScope) else { return }
                    let entries = try GenreBrowser.completeMovieCollectionPlaybackMembers(page)
                    plan = ContainerPlaybackPlanner.genreMovieCollectionPlan(for: fresh, entries: entries,
                        resume: resumePlayback && !shuffle, startsAtFirstEntry: shuffle)
                } else {
                    plan = try await catalog.containerPlayback(
                        for: container, resume: resumePlayback && !shuffle, loadedChildren: loadedChildren,
                        startsAtFirstEntry: startsAtFirstEntry, policy: kidsModePolicy, startingAtCollectionMember: member,
                        collectionSort: collectionSort
                    )
                }
                try Task.checkCancellation()
                if let plan {
                    if plan.kind == .collection {
                        guard accounts?.active == catalog.server?.session, accounts?.activeProfileRevision == profileRevision else { return }
                    }
                    let permitted = kidsModePolicy.visibleItems([plan.first] + plan.upcoming)
                    let queue = shuffle ? permitted.shuffled() : permitted
                    if let first = queue.first {
                        let resume = !shuffle && first.id == plan.first.id ? plan.resumeTicks : 0
                        #if os(tvOS)
                        if member != nil { lastTVContainerPlaybackAction = nil }
                        #endif
                        onReady(ContainerPlaybackPlan(kind: plan.kind, first: first, upcoming: Array(queue.dropFirst()), resumeTicks: resume))
                    } else {
                        message = "There are no playable titles here."
                    }
                } else {
                    message = "There are no playable titles here."
                }
            } catch where Task.isCancelled {
                return
            } catch {
                message = error.localizedDescription
            }
        }
        return true
    }

    private func personShelf(_ people: [MediaItem.Person]) -> some View {
        let heading: String
        if !detailSectionsVisibility.shows(.cast) && detailSectionsVisibility.shows(.crew) {
            heading = String(localized: "Directors and Writers")
        } else if detailSectionsVisibility.shows(.cast) && !detailSectionsVisibility.shows(.crew) {
            heading = String(localized: "Cast")
        } else {
            heading = "Cast and Crew"
        }
        return shelf(heading, items: castItems(people))
    }

    private func castItems(_ people: [MediaItem.Person]) -> [MediaItem] {
        #if os(tvOS)
        let credits = catalog.server?.session.kind == .jellyfin ? people[...] : people.prefix(30)
        #else
        let credits = people.prefix(30)
        #endif
        return credits.map(\.catalogItem)
    }

    private func episodeShelf(_ episodes: [MediaItem]) -> some View {
        #if os(tvOS)
        let returnFocus: Binding<String?>? = detailEpisodeActivityScope == nil ? nil : $episodeShelfReturnFocus
        #else
        let returnFocus: Binding<String?>? = nil
        #endif
        return MediaShelf(catalog: catalog, shelf: CatalogModel.Shelf(title: "Episodes", items: episodes, wide: true),
                          open: open, remotePlaybackAction: episodeRemotePlaybackAction,
                          detailEpisodeActivity: detailEpisodeActivityScope == nil ? nil : detailEpisodeActivityMenu,
                          detailEpisodeReturnFocus: returnFocus)
    }

    private struct DetailEpisodeActivityScope: Equatable {
        let session: ServerSession
        let profileRevision: UUID
        let seriesID: String
        let seasonID: String?
        let style: NativeDetailStyle
        let section: NativeTitleSection?

        func permits(_ episode: MediaItem) -> Bool {
            episode.type == "Episode" && EpisodeQueuePlanner.isEligible(episode)
                && episode.seriesID == seriesID && (seasonID == nil || episode.seasonID == seasonID)
        }
    }

    private var detailEpisodeActivityScope: DetailEpisodeActivityScope? {
        #if os(iOS) || os(tvOS)
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard !kidsModePolicy.enabled, accounts?.kidsMode.isEnabled != true,
              current.id == item.id, current.type == item.type,
              let session = catalog.server?.session, session.kind == .jellyfin,
              let accounts, accounts.active == session else { return nil }
        let isSeason = current.type == "Season"
        guard current.type == "Series" || isSeason,
              let seriesID = isSeason ? current.seriesID : current.id, !seriesID.isEmpty,
              !isSeason || current.id != seriesID else { return nil }
        let section = detailStyle == .spotlight ? spotlightSection : titleSectionSelection.resolved(in: visibleTitleSections)
        return .init(session: session, profileRevision: accounts.activeProfileRevision, seriesID: seriesID,
                     seasonID: isSeason ? current.id : nil, style: detailStyle, section: section)
        #else
        return nil
        #endif
    }

    private func detailEpisodeActivityMenu(for item: MediaItem) -> DetailEpisodeActivityMenu? {
        let episode = catalog.resolved(item)
        guard let scope = detailEpisodeActivityScope, scope.permits(episode) else { return nil }
        let activity = HomeVisibility(data: hiddenHomeTitles)
        let accountID = scope.session.accountID
        let resume = HomeVisibility.hasResumeBookmark(episode) && activity.showsInContinueWatching(episode, accountID: accountID)
        let nextUp = activity.showsInNextUp(episode, accountID: accountID)
        let commands = episodeDetailCommands(for: episode, scope: scope)
        #if os(tvOS)
        let actionInProgress = episodeActivityTask != nil || episodePlaylist != nil || tvPlaybackIsPresented
        #else
        let actionInProgress = episodeActivityTask != nil || episodePlaylist != nil
        #endif
        return .init(episodeID: episode.id, offersResume: resume, offersNextUp: nextUp, disabled: actionInProgress, hide: { row in
            performEpisodeDetailAction(episode, scope: scope) { fresh, _ in
                var activity = HomeVisibility(data: hiddenHomeTitles)
                switch row {
                case .resume:
                    guard HomeVisibility.hasResumeBookmark(fresh), activity.showsInContinueWatching(fresh, accountID: accountID) else { return }
                    activity.hide(fresh, accountID: accountID)
                case .nextUp:
                    guard activity.showsInNextUp(fresh, accountID: accountID) else { return }
                    activity.hideFromNextUp(fresh, accountID: accountID)
                }
                hiddenHomeTitles = activity.data
            }
        }, commands: commands)
    }

    private func performEpisodeDetailAction(_ episode: MediaItem, scope: DetailEpisodeActivityScope,
                                            onFailure: (@MainActor () -> Void)? = nil,
                                            action: @escaping @MainActor (MediaItem, MediaItem) async throws -> Void) {
        guard episodeActivityTask == nil, detailEpisodeActivityScope == scope,
              let server = catalog.server, server.session == scope.session else { return }
        guard episodePlaylist == nil else { return }
        #if os(tvOS)
        guard !tvPlaybackIsPresented else { return }
        #endif
        episodeActivityTask = Task {
            defer { episodeActivityTask = nil }
            do {
                let fresh = try await server.item(episode.id)
                try Task.checkCancellation()
                guard detailEpisodeActivityScope == scope else { return }
                guard fresh.id == episode.id, scope.permits(fresh) else { throw MediaServerError.invalidResponse }

                let series = try await server.item(scope.seriesID)
                try Task.checkCancellation()
                guard detailEpisodeActivityScope == scope else { return }
                guard series.id == scope.seriesID, series.type == "Series" else { throw MediaServerError.invalidResponse }

                if let seasonID = scope.seasonID {
                    let season = try await server.item(seasonID)
                    try Task.checkCancellation()
                    guard detailEpisodeActivityScope == scope else { return }
                    guard season.id == seasonID, season.type == "Season", season.seriesID == scope.seriesID else {
                        throw MediaServerError.invalidResponse
                    }
                }
                try await action(fresh, series)
            } catch where !Task.isCancelled && detailEpisodeActivityScope == scope {
                onFailure?()
                message = error.localizedDescription
            } catch {}
        }
    }

    private struct DetailEpisodeCardSelection: Identifiable {
        let id = UUID()
        let episode: MediaItem
        let scope: DetailEpisodeActivityScope
    }

    private func episodeDetailCommands(for episode: MediaItem, scope: DetailEpisodeActivityScope) -> DetailEpisodeActivityMenu.Commands {
        let watched = episode.userData?.played == true
        let favorite = episode.userData?.isFavorite == true
        let playbackTitle: LocalizedStringKey = resumePlayback && HomeVisibility.hasResumeBookmark(episode) ? "Resume" : "Play"
        let playAction: (() -> Void)?
        if let playEpisodeFromDetailsMenu {
            playAction = {
                performEpisodeDetailAction(episode, scope: scope) { fresh, _ in
                    let intent = NativeMediaBarActivation.Intent(item: fresh, accountID: scope.session.accountID, source: .searchTVTitle,
                                                                 acceptsItem: scope.permits) {
                        detailEpisodeActivityScope == scope && episodePlaylist == nil
                    }
                    #if os(tvOS)
                    episodePlaybackReturn = DetailEpisodeCardSelection(episode: fresh, scope: scope)
                    #endif
                    if !(await playEpisodeFromDetailsMenu(intent)) {
                        #if os(tvOS)
                        episodePlaybackReturn = nil
                        #endif
                        if !Task.isCancelled, detailEpisodeActivityScope == scope {
                            message = String(localized: "Playback Unavailable")
                        }
                    }
                }
            }
        } else {
            playAction = nil
        }
        let playlistAction: (() -> Void)? = kidsModePolicy.allows(.editLibrary) ? {
            performEpisodeDetailAction(episode, scope: scope) { fresh, _ in
                guard kidsModePolicy.allows(.editLibrary) else { return }
                let selection = DetailEpisodeCardSelection(episode: fresh, scope: scope)
                #if os(tvOS)
                episodePlaylistReturn = selection
                #endif
                episodePlaylist = selection
            }
        } : nil
        let goToSeries: (() -> Void)?
        if scope.seasonID != nil, scope.style != .spotlight, permitsEpisodeCardSeriesNavigation, let openFullDetails {
            #if os(tvOS)
            let retainFocusOnRefusal: (@MainActor () -> Void)? = {
                episodeSeriesReturn = DetailEpisodeCardSelection(episode: episode, scope: scope)
            }
            #else
            let retainFocusOnRefusal: (@MainActor () -> Void)? = nil
            #endif
            goToSeries = {
                performEpisodeDetailAction(episode, scope: scope, onFailure: retainFocusOnRefusal) { fresh, series in
                    guard kidsModePolicy.allows(series) else { return }
                    #if os(tvOS)
                    episodeSeriesReturn = DetailEpisodeCardSelection(episode: fresh, scope: scope)
                    #endif
                    openFullDetails(series)
                }
            }
        } else {
            goToSeries = nil
        }
        return .init(play: playAction, playTitle: playbackTitle, watched: watched, favorite: favorite, setWatched: {
            performEpisodeDetailAction(episode, scope: scope) { fresh, _ in
                try await catalog.updateJellyfinEpisodeWatched(itemID: fresh.id, seriesID: scope.seriesID,
                                                               seasonID: scope.seasonID, enabled: !watched) {
                    detailEpisodeActivityScope == scope
                }
            }
        }, setFavorite: {
            performEpisodeDetailAction(episode, scope: scope) { fresh, _ in
                try await catalog.updateJellyfinFavorite(itemID: fresh.id, type: "Episode", seriesID: scope.seriesID,
                                                        seasonID: scope.seasonID, enabled: !favorite) {
                    detailEpisodeActivityScope == scope
                }
            }
        }, addToPlaylist: playlistAction, goToSeries: goToSeries)
    }

    private func episodePlaylistBinding(inSpotlight: Bool) -> Binding<DetailEpisodeCardSelection?> {
        Binding {
            guard let episodePlaylist, (episodePlaylist.scope.style == .spotlight) == inSpotlight else { return nil }
            return episodePlaylist
        } set: {
            episodePlaylist = $0
        }
    }

    @ViewBuilder private func episodePlaylistPicker(_ selection: DetailEpisodeCardSelection) -> some View {
        let isCurrent: @MainActor () -> Bool = {
            episodePlaylist?.id == selection.id && detailEpisodeActivityScope == selection.scope && kidsModePolicy.allows(.editLibrary)
        }
        if let server = catalog.server, isCurrent() {
            AddToLibraryListView(client: LibraryListsClient(server: server), kind: .playlist, item: selection.episode,
                                 privatePlaylistIsCurrent: isCurrent, verifiesPrivatePlaylistMembership: true,
                                 allowsPrivatePlaylistCreation: true, privatePlaylistEpisodeSeasonID: selection.scope.seasonID)
        }
    }

    private func episodePlaylistDismissed() {
        #if os(tvOS)
        guard let selection = episodePlaylistReturn else { return }
        episodePlaylistReturn = nil
        restoreEpisodeCardFocus(selection)
        #endif
    }

    #if os(tvOS)
    private func restoreEpisodeSeriesReturnFocus() {
        guard let selection = episodeSeriesReturn else { return }
        episodeSeriesReturn = nil
        restoreEpisodeCardFocus(selection)
    }

    private func restoreEpisodeCardFocus(_ selection: DetailEpisodeCardSelection) {
        guard detailEpisodeActivityScope == selection.scope, episodePlaylist == nil, !tvPlaybackIsPresented else { return }
        if selection.scope.style == .spotlight {
            spotlightEpisodeFocus = nil
            Task {
                await Task.yield()
                guard detailEpisodeActivityScope == selection.scope, episodePlaylist == nil, !tvPlaybackIsPresented else { return }
                spotlightEpisodeFocus = selection.episode.id
            }
        } else {
            episodeShelfReturnFocus = selection.episode.id
        }
    }
    #endif

    private var episodeRemotePlaybackAction: ((MediaItem) -> (() -> Bool)?)? {
        #if os(tvOS)
        guard catalog.server?.session.kind == .jellyfin, kidsModePolicy.allows(.play),
              let playEpisodeFromCard else { return nil }
        return { episode in
            guard EpisodeQueuePlanner.isEligible(episode), kidsModePolicy.allows(episode) else { return nil }
            return { playEpisodeFromCard(catalog.resolved(episode)) }
        }
        #else
        return nil
        #endif
    }

    private func collectionMemberShelf(_ title: String) -> some View {
        #if os(tvOS)
        MediaShelf(catalog: catalog, shelf: CatalogModel.Shelf(title: title, items: children), open: open,
                   remotePlaybackAction: collectionMemberRemotePlaybackAction,
                   restoresRemotePlaybackFocus: lastTVContainerPlaybackAction == nil)
        #else
        shelf(title, items: children)
        #endif
    }

    #if os(tvOS)
    private var collectionMemberRemotePlaybackAction: ((MediaItem) -> (() -> Bool)?)? {
        guard genreCollectionScope == nil, let playContainer, kidsModePolicy.allows(.play) else { return nil }
        return { member in
            guard ContainerPlaybackPlanner.isPlayableCollectionVideo(member), kidsModePolicy.allows(member) else { return nil }
            return { prepareContainerPlayback(startingAtCollectionMember: member, onReady: playContainer) }
        }
    }
    #endif

    private func shelf(_ title: String, items: [MediaItem], wide: Bool = false) -> some View {
        MediaShelf(catalog: catalog, shelf: CatalogModel.Shelf(title: title, items: items, wide: wide), open: open)
    }

    private var metadata: String {
        var information: [String] = []
        if !current.metadata.isEmpty { information.append(current.metadata) }
        if !kidsModePolicy.enabled, let rating = current.officialRating { information.append(rating) }
        if let duration = current.runtimeTicks, duration >= 600_000_000 {
            let minutes = duration / 600_000_000
            information.append(minutes > 59 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m")
        }
        if let genres = current.genres { information.append(contentsOf: genres.prefix(3)) }
        return information.joined(separator: " • ")
    }

    private var artHeight: CGFloat {
        #if os(tvOS)
        return 500
        #else
        return sizeClass == .regular ? 360 : 205
        #endif
    }

    private func discoverTrailer(_ request: TrailerLookup?) async {
        discoveredTrailer = nil
        guard let request, let choice = try? await TitleTrailerFallback(context: request.context).trailer(request.query),
              !Task.isCancelled, request == trailerLookup else { return }
        discoveredTrailer = (request, choice)
    }

    private func load() async {
        guard !usesJellyfinPersonFilmography else { return }
        let collectionScope = genreCollectionScope
        guard kidsModePolicy.allows(item), collectionScope.map(authorizesGenreCollection) ?? true else { return }
        #if os(iOS)
        let detailViewer = verifiedDetailViewer
        #endif
        checkedTrailersFor = nil
        let showChildren = item.hasChildren
        loadingChildren = showChildren
        defer { loadingChildren = false }
        let loadsRelatedItems = !kidsModePolicy.enabled && collectionScope == nil
        async let matching = loadsRelatedItems ? catalog.related(to: item) : []
        async let bonus = loadsRelatedItems ? catalog.extras(for: item) : []
        async let previews = loadsRelatedItems ? catalog.trailers(for: item) : []
        do {
            var loaded = try await loadCatalogDetails()
            try Task.checkCancellation()
            if let collectionScope {
                guard authorizesGenreCollection(collectionScope) else { return }
                guard loaded.id == collectionScope.collectionID, loaded.type == "BoxSet" else {
                    throw MediaServerError.invalidResponse
                }
            }
            loaded.seasonContextID = item.seasonContextID
            loaded.seasonContextNumber = item.seasonContextNumber
            fetched = loaded
            #if os(iOS)
            if let detailViewer, detailViewer == verifiedDetailViewer, loaded.id == item.id, loaded.type == item.type {
                verifiedDetailTitle = (detailViewer, loaded)
            }
            #endif
            let accountID = catalog.server?.session.accountID ?? "demo"
            if let intent = homePlaybackIntent, intent.take(authorized: loaded, accountID: accountID, policy: kidsModePolicy) {
                #if os(iOS)
                if intent.prefersSavedActivityOriginal {
                    if intent.authorizesSavedActivityOriginal,
                       !playVisibleDownloadedOriginal(authorizes: { intent.authorizesSavedActivityOriginal }) {
                        startPrimaryPlayback()
                    }
                } else {
                    startPrimaryPlayback()
                }
                #else
                startPrimaryPlayback()
                #endif
            }
        } catch where Task.isCancelled || error is CancellationError {
            return
        } catch {
            message = error.localizedDescription
            if collectionScope != nil { return }
        }
        if kidsModePolicy.allows(current), current.hasChildren {
            do {
                let entries: [MediaItem]
                if let collectionScope {
                    guard authorizesGenreCollection(collectionScope), let server = catalog.server else { return }
                    entries = try await GenreBrowser(server: server).collectionMembers(collectionID: collectionScope.collectionID,
                        genre: collectionScope.genre, scope: collectionScope.type) {
                            authorizesGenreCollection(collectionScope)
                        }
                } else {
                    entries = try await catalog.children(of: current)
                }
                try Task.checkCancellation()
                children = kidsModePolicy.visibleItems(entries)
            } catch where Task.isCancelled {
                return
            } catch {
                if message == nil { message = error.localizedDescription }
            }
        }
        let siblings = await matching
        let bonusItems = await bonus
        let trailerItems = await previews
        guard !Task.isCancelled else { return }
        related = siblings
        extras = bonusItems.filter { !$0.isTrailer }
        var seen = Set<String>()
        trailers = (trailerItems + bonusItems.filter(\.isTrailer)).filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        checkedTrailersFor = item.id
    }

    private func removePlaylistEntry(_ removal: PlaylistEntryRemoval) {
        mutate {
            guard playlistRemovalScope == removal.scope, removal.isPresent(in: children),
                  let server = catalog.server else { return }
            let client = LibraryListsClient(server: server)
            try await client.removePlaylistEntry(removal, from: current, whileCurrent: { playlistRemovalScope == removal.scope }) {
                children = kidsModePolicy.visibleItems($0)
            }
        }
    }

    private func mutate(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !updating else { return }
        updating = true
        Task {
            defer { updating = false }
            do { try await operation() }
            catch { message = error.localizedDescription }
        }
    }
}

// Each detail style has a separate type boundary so opening a title only instantiates its selected layout.
private struct MediaDetailLayout: View {
    let style: NativeDetailStyle
    let classic: (Bool) -> AnyView
    let premiere: (CGFloat, Bool) -> AnyView
    let content: () -> AnyView
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        switch style {
        case .classic:
            GeometryReader { geometry in
                classic(geometry.size.width < 700 || dynamicTypeSize.isAccessibilitySize)
            }
        case .premiere:
            GeometryReader { geometry in
                #if os(tvOS)
                let fillsViewport = true
                #else
                let fillsViewport = geometry.size.width > geometry.size.height
                #endif
                premiere(NativeDetailStyle.premiereHeroHeight(for: geometry.size, fillsViewport: fillsViewport), fillsViewport)
            }
        default:
            content()
        }
    }
}

#if os(iOS)
private struct JellyfinEpisodeDownloadSheet: View {
    let client: JellyfinEpisodeDownloadBatchClient
    let target: JellyfinEpisodeDownloadTarget
    let isCurrent: @MainActor () -> Bool
    let enqueue: @MainActor ([MediaItem], OfflineDownloadQuality) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var batch: JellyfinEpisodeDownloadBatch?
    @State private var scope: JellyfinEpisodeDownloadBatch.Scope?
    @State private var requestedQuality: OfflineDownloadQuality?
    @State private var failure = false
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            List {
                if failure {
                    ContentUnavailableView("Could not load items to download", systemImage: "arrow.down.circle")
                        .accessibilityIdentifier("detail.episode-downloads.error")
                    Button("Retry") {
                        requestedQuality = nil
                        scope = nil
                        batch = nil
                        failure = false
                        attempt += 1
                    }
                } else if let batch, let scope {
                    ForEach(batch.qualities(for: scope)) { quality in
                        Button {
                            requestedQuality = quality
                        } label: {
                            VStack(alignment: .leading) {
                                Text(quality.title)
                                if let bytes = batch.estimatedSize(for: scope, quality: quality) {
                                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("detail.episode-downloads.quality." + quality.rawValue)
                        .disabled(requestedQuality != nil)
                    }
                    if requestedQuality != nil { ProgressView("Loading items...") }
                } else if let batch {
                    ForEach(JellyfinEpisodeDownloadBatch.Scope.allCases) { choice in
                        let count = batch.entries(for: choice).count
                        Button {
                            scope = choice
                        } label: {
                            VStack(alignment: .leading) {
                                Text(choice.title)
                                Text(DownloadCatalog.Series.episodeCountLabel(count))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityValue(Text(String(count)))
                        .accessibilityIdentifier("detail.episode-downloads.scope." + choice.rawValue)
                        .disabled(count == 0)
                    }
                } else {
                    ProgressView("Loading items...")
                }
            }
            .navigationTitle(scope == nil ? Text("What to download") : Text("Download Quality"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("detail.episode-downloads.cancel")
                }
            }
        }
        .task(id: attempt) {
            do {
                let loaded = try await client.load(target)
                guard !Task.isCancelled, isCurrent() else { return }
                batch = loaded
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                failure = true
            }
        }
        .task(id: requestedQuality) {
            guard let quality = requestedQuality, let batch, let scope, isCurrent() else { return }
            do {
                let verified = try await client.load(target)
                let entries = verified.entries(for: scope)
                guard !Task.isCancelled, isCurrent() else { return }
                guard entries.map(\.identity) == batch.entries(for: scope).map(\.identity),
                      verified.qualities(for: scope).contains(quality) else {
                    failure = true
                    return
                }
                enqueue(entries.map(\.item), quality)
                dismiss()
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                failure = true
            }
        }
    }
}
#endif

private struct MediaDetailStackedScroll: View {
    let header: AnyView
    let children: AnyView?
    let sections: AnyView

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header.padding(.horizontal, CatalogLayout.inset)
                if let children { children }
                sections
            }
            .padding(.vertical, CatalogLayout.inset)
        }
    }
}

private struct NativeTitleEpisodes<Content: View>: View {
    let catalog: CatalogModel
    let seriesID: String
    let seasonID: String?
    let seasonNumber: Int?
    let content: ([MediaItem]) -> Content

    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var episodes: [MediaItem]?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let episodes {
                let visible = kidsModePolicy.visibleItems(episodes)
                if visible.isEmpty {
                    Text("No episodes found.").foregroundStyle(.secondary).padding(.horizontal, CatalogLayout.inset)
                } else {
                    content(visible)
                }
            } else if failed {
                Button("Retry Loading Episodes", systemImage: "arrow.clockwise") { attempt += 1 }
                    .padding(.horizontal, CatalogLayout.inset)
            } else {
                ProgressView("Loading Episodes").padding(.horizontal, CatalogLayout.inset)
            }
        }
        .task(id: attempt) {
            failed = false
            do {
                let loaded = try await catalog.episodes(seriesID: seriesID, seasonID: seasonID)
                try Task.checkCancellation()
                if seasonID == nil, let seasonNumber {
                    episodes = loaded.filter { $0.parentIndexNumber == seasonNumber }
                } else {
                    episodes = loaded
                }
            } catch where Task.isCancelled {
                return
            } catch {
                failed = true
            }
        }
    }
}

#if os(tvOS)
private struct JellyfinCollectionPlaylistOrderView: View {
    let catalog: CatalogModel
    let collection: MediaItem
    let policy: KidsModePolicy
    let returningTo: String?
    let playRow: ((MediaItem, [String]) async throws -> Bool)?
    @Binding var sort: JellyfinCollectionPlaylistSort
    @State private var index: CatalogModel.JellyfinCollectionPlaylistIndex?
    @State private var failed = false
    @State private var preparingRow: String?
    @State private var playbackFailed = false
    @FocusState private var focus: Focus?
    @Environment(\.resetFocus) private var resetFocus
    @Namespace private var playlistFocusScope

    private enum Focus: Hashable {
        case sort(JellyfinCollectionPlaylistSort)
        case row(String)
    }

    private var items: [MediaItem]? {
        index.map { CatalogModel.jellyfinCollectionPlaylistItems($0, sortedBy: sort) }
    }

    private var restorableRow: String? {
        guard let returningTo, items?.contains(where: { $0.id == returningTo }) == true else { return nil }
        return returningTo
    }

    var body: some View {
        ScrollViewReader { scroll in
            NavigationStack {
                List {
                    sortOptions
                    playlistItems
                }
                .navigationTitle("Playlist Order")
                .defaultFocus($focus, restorableRow.map(Focus.row) ?? .sort(sort), priority: .userInitiated)
                .focusScope(playlistFocusScope)
                .task(id: restorableRow) {
                    guard let restorableRow else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    scroll.scrollTo(restorableRow, anchor: .center)
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    resetFocus(in: playlistFocusScope)
                    focus = .row(restorableRow)
                }
            }
        }
        .alert("Playback Unavailable", isPresented: $playbackFailed) {
            Button("OK", role: .cancel) {}
        }
        .task(id: preparingRow) { await prepareSelection() }
        .task {
            do {
                let loaded = try await catalog.jellyfinCollectionPlaylistIndex(for: collection, policy: policy)
                try Task.checkCancellation()
                index = loaded
            } catch where Task.isCancelled {
                return
            } catch {
                failed = true
            }
        }
    }

    private var sortOptions: some View {
        Section("Playlist Sort Options") {
            ForEach(JellyfinCollectionPlaylistSort.allCases, id: \.self) { choice in
                Button {
                    if preparingRow == nil { sort = choice }
                } label: {
                    HStack {
                        Text(choice.title)
                        Spacer()
                        if sort == choice { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focus, equals: .sort(choice))
                .accessibilityAddTraits(sort == choice ? .isSelected : [])
                .accessibilityIdentifier("detail.collection-sort." + choice.rawValue)
            }
        }
    }

    @ViewBuilder private var playlistItems: some View {
        if let items {
            Section("Titles") {
                if items.isEmpty { Text("No playable titles found.") }
                ForEach(items) { item in
                    Group {
                        if playRow == nil {
                            Text(item.name).focusable()
                        } else {
                            Button {
                                if preparingRow == nil { preparingRow = item.id }
                            } label: {
                                Label(item.name, systemImage: "play.fill")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focused($focus, equals: .row(item.id))
                        }
                    }
                    .accessibilityIdentifier("detail.collection-playlist.item." + item.id)
                    .id(item.id)
                }
            }
        } else if failed {
            ContentUnavailableView("Playlist Unavailable", systemImage: "exclamationmark.circle")
        } else {
            ProgressView()
        }
    }

    private func prepareSelection() async {
        guard let preparingRow, let items, let item = items.first(where: { $0.id == preparingRow }), let playRow else { return }
        do {
            let prepared = try await playRow(item, items.map(\.id))
            if !Task.isCancelled { playbackFailed = !prepared }
        } catch where Task.isCancelled {
            return
        } catch {
            playbackFailed = true
        }
        self.preparingRow = nil
    }
}

private extension JellyfinCollectionPlaylistSort {
    var title: LocalizedStringResource {
        switch self {
        case .automatic: LocalizedStringResource("Automatic")
        case .server: LocalizedStringResource("Server Order")
        case .title: LocalizedStringResource("Alphabetical")
        case .releaseAscending: LocalizedStringResource("Release Order (Ascending)")
        case .releaseDescending: LocalizedStringResource("Release Order (Descending)")
        }
    }
}
#endif

private enum CatalogListActions {
    static func canManage(_ item: MediaItem) -> Bool {
        if LibraryListKind(item: item) != nil { return true }
        return item.isPlayable || ["Series", "Season", "MusicAlbum", "MusicArtist", "Photo"].contains(item.type)
    }
}


#if os(iOS) || os(tvOS)
struct PersonFilmographySortPreferences {
    static let storageKey = "jellyfinPersonSortByAccount"

    enum Order: String, CaseIterable, Identifiable {
        case alphabetical
        case newestFirst = "releaseDateDesc"
        case oldestFirst = "releaseDateAsc"

        var id: Self { self }

        var title: LocalizedStringResource {
            switch self {
            case .alphabetical: LocalizedStringResource("Alphabetical")
            case .newestFirst: LocalizedStringResource("Release Order (Descending)")
            case .oldestFirst: LocalizedStringResource("Release Order (Ascending)")
            }
        }
    }

    private var orders: [String: String]

    init(data: Data = Data()) {
        orders = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(orders)) ?? Data() }

    func order(for session: ServerSession) -> Order {
        guard session.kind == .jellyfin, !session.userID.isEmpty else { return .alphabetical }
        return orders[session.accountID].flatMap(Order.init(rawValue:)) ?? .alphabetical
    }

    mutating func set(_ order: Order, for session: ServerSession) {
        guard session.kind == .jellyfin, !session.userID.isEmpty else { return }
        orders[session.accountID] = order.rawValue
    }
}

private struct JellyfinPersonFilmography {
    static let itemTypes = ["Movie", "Series", "MusicVideo", "Episode"]
    static let limit = 100

    enum Category: String, CaseIterable, Identifiable {
        case movies, series, guestAppearances, musicVideos

        var id: Self { self }

        var title: LocalizedStringResource {
            switch self {
            case .movies: LocalizedStringResource("Movies")
            case .series: LocalizedStringResource("Series")
            case .guestAppearances: LocalizedStringResource("Guest Appearances")
            case .musicVideos: LocalizedStringResource("Music Videos")
            }
        }
    }

    struct Credit: Identifiable {
        let item: MediaItem
        let role: String?
        let release: Date?
        var id: String { item.id }
    }

    private let grouped: [Category: [Credit]]

    init(items: [MediaItem], personID: String) {
        var seen = Set<String>()
        let media = items.prefix(Self.limit).filter {
            Self.itemTypes.contains($0.type) && !$0.id.isEmpty && seen.insert($0.id.lowercased()).inserted
        }
        let seriesIDs = Set(media.lazy.filter { $0.type == "Series" }.map { $0.id.lowercased() })
        var groups: [Category: [Credit]] = [:]
        for item in media {
            let category: Category = switch item.type {
            case "Movie": .movies
            case "Series": .series
            case "MusicVideo": .musicVideos
            default: .guestAppearances
            }
            if category == .guestAppearances, let parent = item.seriesID, seriesIDs.contains(parent.lowercased()) {
                continue
            }
            let role = item.people?.lazy.filter { $0.id.caseInsensitiveCompare(personID) == .orderedSame }
                .compactMap { credit -> String? in
                    let lines = credit.role?.split(whereSeparator: \.isNewline)
                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
                    return lines.isEmpty ? nil : lines.joined(separator: ", ")
                }.first
            groups[category, default: []].append(Credit(item: item, role: role, release: Self.releaseDate(item)))
        }
        grouped = groups
    }

    var categories: [Category] { Category.allCases.filter { grouped[$0] != nil } }

    func credits(in category: Category, orderedBy order: PersonFilmographySortPreferences.Order) -> [Credit] {
        (grouped[category] ?? []).sorted { lhs, rhs in
            if order != .alphabetical {
                switch (lhs.release, rhs.release) {
                case let (left?, right?) where left != right:
                    return order == .oldestFirst ? left < right : left > right
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            }
            let name = lhs.item.name.localizedStandardCompare(rhs.item.name)
            guard name != .orderedSame else { return lhs.id < rhs.id }
            return order == .newestFirst && lhs.release != nil ? name == .orderedDescending : name == .orderedAscending
        }
    }

    private static func releaseDate(_ item: MediaItem) -> Date? {
        if let premiere = item.premiereDate {
            let timestamp = premiere.count == 10 ? premiere + "T00:00:00Z" : premiere
            let format = Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains("."))
            if let date = try? format.parse(timestamp) { return date }
        }
        guard let year = item.productionYear else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: .gmt, year: year, month: 1, day: 1))
    }
}
#endif
