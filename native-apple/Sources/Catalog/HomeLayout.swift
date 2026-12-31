import Foundation

enum HomeActivityDefaultAction: String, CaseIterable, Sendable {
    case details
    case play

    var title: LocalizedStringResource {
        switch self {
        case .details: "Go to Details"
        case .play: "Play immediately"
        }
    }
}

enum HomeNextUpWindow: Int, CaseIterable, Sendable {
    case unlimited = 0
    case days30 = 30
    case days90 = 90
    case days180 = 180
    case days365 = 365
    case days730 = 730

    static func supports(_ kind: ServerKind) -> Bool { kind == .jellyfin }

    func cutoff(at date: Date) -> Date? {
        self == .unlimited ? nil : date.addingTimeInterval(-Double(rawValue) * 86_400)
    }
}

struct HomeCardPresentation: Codable, Equatable {
    var hidesDescription = false
    var hidesWatchProgress = false
    private var hiddenUnwatchedCount: Bool?

    var hidesUnwatchedCount: Bool {
        get { hiddenUnwatchedCount == true }
        set { hiddenUnwatchedCount = newValue ? true : nil }
    }
}

struct HomeLayout {
    static let storageKey = "homeLayoutByAccount"
    static let featured = "builtin:featured"
    static let pinnedLibraries = "builtin:pinned"
    static let resume = "builtin:resume"
    static let resumeAudio = "builtin:resumeAudio"
    static let nextUp = "builtin:next"
    static let latest = "builtin:latest"
    static let recentlyReleased = "builtin:recentlyReleased"
    static let genres = "builtin:genres"
    static let studios = "builtin:studios"
    static let rewatch = "builtin:rewatch"
    static let seasonal = "builtin:seasonal"
    static let onNow = "builtin:onNow"
    static let liveTV = "builtin:liveTV"

    private struct PeerOrder: Codable {
        let endpoint: URL
        let rows: [String]
        var activityMerged: Bool? = nil

        func rowsForActivityMode(_ merged: Bool) -> [String] {
            guard let activityMerged, activityMerged != merged else { return rows }
            return rows.filter { $0 != HomeLayout.resume && $0 != HomeLayout.nextUp }
        }
    }

    private struct AccountLayout: Codable {
        var order: [String] = []
        var peerOrder: PeerOrder?
        var hidden: Set<String> = []
        var pinned: Set<String> = []
        var explicitlyEnabled: Set<String>?
        var recommendationOptions: HomeRecommendationOptions?
        var rewatchOptions: RewatchOptions?
        var customRows: [HomeCustomRow]?
        var discoversCollectionRows: Bool?
        var discoversPlaylistRows: Bool?
        var discoversGenreRows: Bool?
        var showsDiscoveredCollectionEpisodes: Bool?
        var showsDiscoveredPlaylistEpisodes: Bool?
        var collectionRowOptions: HomeLibraryListRowOptions?
        var playlistRowOptions: HomeLibraryListRowOptions?
        var externalRows: [ExternalHomeRow]?
        var hiddenMoonbaseExternalRows: Set<String>?
        var moonbaseExternalRowReceipts: [String: Data]?
        var moonbaseExternalRowCompanions: [String: URL]?
        var pendingMoonbaseExternalRemovals: [String: Data]?
        var shelfVisibilityBeforeEdits: [String: Bool]?
        var shelfVisibilitySubmission: [String: Bool]?
        var releaseCalendarOptions: HomeReleaseCalendarOptions?
        var latestOptions: FederatedHomeLatest.Options?
        var recentlyReleasedSeriesType: RecentlyReleasedSeriesType?
        var mergesContinueWatchingAndNextUp: Bool?
        var syncsActivityGrouping: Bool?
        var activityDefaultAction: String?
        var nextUpMaxDays: Int?
        var genreOptions: FederatedHomeGenres.Options?
        var studioOptions: HomeStudioShelf.Options?
        var displaysStudioRow: Bool?
        var displaysFavoriteRows: Bool?
        var favoriteRowOptions: HomeFavoriteRowOptions?
        var cardPresentation: HomeCardPresentation?
        var seasonalHomePreferences: SeasonalHomePreferences?
        var syncsSeasonalPreferences: Bool?
        var pendingSeasonalPreferences: MoonbaseSeasonalPreferences?
        var imageTypes: [String: String]?
        var syncsRowImages: Bool?
        var moonbaseRowImageTypes: String?
        var pendingRowImages: [String: MoonbaseHomeRowImages.Change]?
    }

    private var accounts: [String: AccountLayout]

    init(data: Data = Data()) {
        accounts = (try? JSONDecoder().decode([String: AccountLayout].self, from: data)) ?? [:]
    }

    var data: Data {
        (try? JSONEncoder().encode(accounts)) ?? Data()
    }

    static func latestInLibrary(_ id: String) -> String {
        "library:" + id
    }

    static func isLatestInLibrary(_ row: String) -> Bool { row.hasPrefix("library:") }

    func imageType(row: String, accountID: String) -> NativeHomeRowImageType? {
        if syncsRowImages(accountID: accountID), MoonbaseHomeRowImages.supports(row) {
            if let pending = accounts[accountID]?.pendingRowImages?[row] { return pending.type }
            if let wire = accounts[accountID]?.moonbaseRowImageTypes,
               let remote = MoonbaseHomeRowImages(wire: wire).type(for: row) {
                return remote
            }
        }
        guard let value = accounts[accountID]?.imageTypes?[row] else { return nil }
        return NativeHomeRowImageType(rawValue: value)
    }

    mutating func setImageType(_ type: NativeHomeRowImageType?, row: String, accountID: String) {
        var images = accounts[accountID]?.imageTypes ?? [:]
        images[row] = type?.rawValue
        accounts[accountID, default: AccountLayout()].imageTypes = images.isEmpty ? nil : images
        if syncsRowImages(accountID: accountID), MoonbaseHomeRowImages.supports(row) {
            var pending = pendingMoonbaseRowImages(accountID: accountID)
            pending[row] = type.map(MoonbaseHomeRowImages.Change.image) ?? .default
            accounts[accountID, default: AccountLayout()].pendingRowImages = pending
        }
    }

    func syncsRowImages(accountID: String) -> Bool { accounts[accountID]?.syncsRowImages == true }

    mutating func setSyncsRowImages(_ enabled: Bool, accountID: String) {
        accounts[accountID, default: AccountLayout()].syncsRowImages = enabled
        if !enabled {
            accounts[accountID]?.pendingRowImages = nil
            accounts[accountID]?.moonbaseRowImageTypes = nil
        }
    }

    func pendingMoonbaseRowImages(accountID: String) -> [String: MoonbaseHomeRowImages.Change] {
        accounts[accountID]?.pendingRowImages ?? [:]
    }

    mutating func applyMoonbaseRowImages(_ images: MoonbaseHomeRowImages?,
                                        confirmed: [String: MoonbaseHomeRowImages.Change], accountID: String) {
        guard syncsRowImages(accountID: accountID) else { return }
        accounts[accountID, default: AccountLayout()].moonbaseRowImageTypes = images?.wire
        var pending = pendingMoonbaseRowImages(accountID: accountID)
        for (row, change) in confirmed where pending[row] == change { pending[row] = nil }
        accounts[accountID]?.pendingRowImages = pending.isEmpty ? nil : pending
    }

    func cardPresentation(accountID: String) -> HomeCardPresentation {
        accounts[accountID]?.cardPresentation ?? .init()
    }

    mutating func setCardPresentation(_ presentation: HomeCardPresentation, accountID: String) {
        accounts[accountID, default: AccountLayout()].cardPresentation = presentation
    }

    func latestOptions(accountID: String) -> FederatedHomeLatest.Options {
        accounts[accountID]?.latestOptions ?? .init()
    }

    mutating func setLatestOptions(_ options: FederatedHomeLatest.Options, accountID: String) {
        accounts[accountID, default: AccountLayout()].latestOptions = options
    }

    func recentlyReleasedSeriesType(accountID: String) -> RecentlyReleasedSeriesType {
        accounts[accountID]?.recentlyReleasedSeriesType ?? .series
    }

    mutating func setRecentlyReleasedSeriesType(_ type: RecentlyReleasedSeriesType, accountID: String) {
        accounts[accountID, default: AccountLayout()].recentlyReleasedSeriesType = type
    }

    func genreOptions(accountID: String) -> FederatedHomeGenres.Options {
        accounts[accountID]?.genreOptions ?? .init()
    }

    mutating func setGenreOptions(_ options: FederatedHomeGenres.Options, accountID: String) {
        accounts[accountID, default: AccountLayout()].genreOptions = options
    }

    func favoriteRowOptions(accountID: String) -> HomeFavoriteRowOptions {
        accounts[accountID]?.favoriteRowOptions ?? .init()
    }

    mutating func setFavoriteRowOptions(_ options: HomeFavoriteRowOptions, accountID: String) {
        accounts[accountID, default: AccountLayout()].favoriteRowOptions = options
    }

    func displaysFavoriteRows(accountID: String) -> Bool {
        accounts[accountID]?.displaysFavoriteRows ?? HomeSupplement.allCases.contains {
            $0.isFavorite && isEnabled(row: $0.id, accountID: accountID)
        }
    }

    mutating func setDisplaysFavoriteRows(_ displayed: Bool, accountID: String) {
        accounts[accountID, default: AccountLayout()].displaysFavoriteRows = displayed
    }

    mutating func setFavoriteRowEnabledInLayout(_ enabled: Bool, row: String, accountID: String) {
        let displayed = displaysFavoriteRows(accountID: accountID)
        setDisplaysFavoriteRows(displayed, accountID: accountID)
        setEnabled(enabled, row: row, accountID: accountID)
    }

    func displaysStudioRow(accountID: String) -> Bool {
        accounts[accountID]?.displaysStudioRow ?? isEnabled(row: Self.studios, accountID: accountID)
    }

    mutating func setDisplaysStudioRow(_ displayed: Bool, accountID: String) {
        accounts[accountID, default: AccountLayout()].displaysStudioRow = displayed
        setEnabled(displayed, row: Self.studios, accountID: accountID)
    }

    mutating func setStudioRowEnabledInLayout(_ enabled: Bool, accountID: String) {
        let displayed = displaysStudioRow(accountID: accountID)
        accounts[accountID, default: AccountLayout()].displaysStudioRow = displayed
        setEnabled(enabled, row: Self.studios, accountID: accountID)
    }

    func studioOptions(accountID: String) -> HomeStudioShelf.Options {
        accounts[accountID]?.studioOptions ?? .init()
    }

    mutating func setStudioOptions(_ options: HomeStudioShelf.Options, accountID: String) {
        accounts[accountID, default: AccountLayout()].studioOptions = options
    }

    @discardableResult
    mutating func saveStudioSelection(_ studioIDs: Set<String>, accountID: String) -> Bool {
        var options = studioOptions(accountID: accountID)
        var selected = options.selected.filter { $0.accountID != accountID }
        selected.formUnion(studioIDs.map { .init(accountID: accountID, studioID: $0) })
        guard selected != options.selected else { return false }
        options.selected = selected
        setStudioOptions(options, accountID: accountID)
        setDisplaysStudioRow(true, accountID: accountID)
        return true
    }

    func seasonalHomePreferences(accountID: String) -> SeasonalHomePreferences {
        accounts[accountID]?.seasonalHomePreferences ?? .init()
    }

    mutating func setSeasonalHomePreferences(_ preferences: SeasonalHomePreferences, accountID: String) {
        let previous = seasonalHomePreferences(accountID: accountID)
        accounts[accountID, default: AccountLayout()].seasonalHomePreferences = preferences
        queueSeasonalPreferences(.init(country: previous.country == preferences.country ? nil : preferences.country,
                                       allYear: previous.allYear == preferences.allYear ? nil : preferences.allYear,
                                       hiddenHolidays: previous.hiddenHolidays == preferences.hiddenHolidays ? nil : preferences.hiddenHolidays),
                                 accountID: accountID)
    }

    func syncsSeasonalPreferences(accountID: String) -> Bool { accounts[accountID]?.syncsSeasonalPreferences == true }

    mutating func setSyncsSeasonalPreferences(_ enabled: Bool, accountID: String) {
        accounts[accountID, default: AccountLayout()].syncsSeasonalPreferences = enabled ? true : nil
        if !enabled { accounts[accountID]?.pendingSeasonalPreferences = nil }
    }

    func pendingSeasonalPreferences(accountID: String) -> MoonbaseSeasonalPreferences {
        accounts[accountID]?.pendingSeasonalPreferences ?? .init()
    }

    mutating func applySyncedSeasonalPreferences(_ remote: MoonbaseSeasonalPreferences,
                                                  confirming changes: MoonbaseSeasonalPreferences, accountID: String) {
        guard syncsSeasonalPreferences(accountID: accountID), pendingSeasonalPreferences(accountID: accountID) == changes else { return }
        var preferences = seasonalHomePreferences(accountID: accountID)
        preferences.country = remote.country ?? preferences.country
        preferences.allYear = remote.allYear ?? preferences.allYear
        preferences.hiddenHolidays = remote.hiddenHolidays ?? preferences.hiddenHolidays
        accounts[accountID, default: AccountLayout()].seasonalHomePreferences = preferences
        if let value = remote.enabled { setEnabled(value, row: Self.seasonal, accountID: accountID) }
        accounts[accountID]?.pendingSeasonalPreferences = nil
    }

    private mutating func queueSeasonalPreferences(_ changes: MoonbaseSeasonalPreferences, accountID: String) {
        guard !changes.isEmpty, syncsSeasonalPreferences(accountID: accountID) else { return }
        let pending = pendingSeasonalPreferences(accountID: accountID).updating(changes)
        accounts[accountID]?.pendingSeasonalPreferences = pending
    }

    func rows(defaults: [String], accountID: String, moonbaseOrderEndpoint: URL? = nil) -> [String] {
        let available = Set(defaults)
        return mergedOrder(defaults, accountID: accountID, moonbaseOrderEndpoint: moonbaseOrderEndpoint).filter(available.contains)
    }

    func enabledRows(defaults: [String], accountID: String, mergingActivity: Bool = false,
                     moonbaseOrderEndpoint: URL? = nil) -> [String] {
        rows(defaults: defaults, accountID: accountID, moonbaseOrderEndpoint: moonbaseOrderEndpoint).filter { row in
            (!mergingActivity || row != Self.nextUp) && isEnabled(row: row, accountID: accountID)
        }
    }

    func syncsActivityGrouping(accountID: String) -> Bool {
        accounts[accountID]?.syncsActivityGrouping == true
    }

    mutating func setSyncsActivityGrouping(_ enabled: Bool, accountID: String) {
        accounts[accountID, default: AccountLayout()].syncsActivityGrouping = enabled ? true : nil
    }

    func mergesContinueWatchingAndNextUp(accountID: String) -> Bool {
        accounts[accountID]?.mergesContinueWatchingAndNextUp == true
    }

    mutating func setMergesContinueWatchingAndNextUp(_ enabled: Bool, accountID: String) {
        accounts[accountID, default: AccountLayout()].mergesContinueWatchingAndNextUp = enabled ? true : nil
    }

    func activityDefaultAction(accountID: String) -> HomeActivityDefaultAction {
        accounts[accountID]?.activityDefaultAction.flatMap(HomeActivityDefaultAction.init(rawValue:)) ?? .details
    }

    mutating func setActivityDefaultAction(_ action: HomeActivityDefaultAction, accountID: String) {
        accounts[accountID, default: AccountLayout()].activityDefaultAction = action == .details ? nil : action.rawValue
    }

    func nextUpWindow(accountID: String) -> HomeNextUpWindow {
        accounts[accountID]?.nextUpMaxDays.flatMap(HomeNextUpWindow.init(rawValue:)) ?? .unlimited
    }

    mutating func setNextUpWindow(_ window: HomeNextUpWindow, accountID: String) {
        accounts[accountID, default: AccountLayout()].nextUpMaxDays = window.rawValue
    }

    mutating func seedNewJellyfinNextUpWindow(accountID: String) -> Bool {
        guard accounts[accountID]?.nextUpMaxDays == nil else { return false }
        setNextUpWindow(.days365, accountID: accountID)
        return true
    }

    func hasEnabledGameShelves(accountID: String) -> Bool {
        accounts[accountID]?.explicitlyEnabled?.contains(where: HomeGameShelf.containsRow) == true
    }

    func showsDiscoveredCollectionEpisodes(accountID: String) -> Bool {
        accounts[accountID]?.showsDiscoveredCollectionEpisodes ?? false
    }

    mutating func setShowsDiscoveredCollectionEpisodes(_ enabled: Bool, accountID: String) {
        accounts[accountID, default: AccountLayout()].showsDiscoveredCollectionEpisodes = enabled
    }

    func collectionRowOptions(accountID: String) -> HomeLibraryListRowOptions {
        accounts[accountID]?.collectionRowOptions ?? HomeLibraryListRowOptions()
    }

    mutating func setCollectionRowOptions(_ options: HomeLibraryListRowOptions, accountID: String) {
        accounts[accountID, default: AccountLayout()].collectionRowOptions = options
    }

    func showsDiscoveredPlaylistEpisodes(accountID: String) -> Bool {
        accounts[accountID]?.showsDiscoveredPlaylistEpisodes ?? false
    }

    mutating func setShowsDiscoveredPlaylistEpisodes(_ enabled: Bool, accountID: String) {
        accounts[accountID, default: AccountLayout()].showsDiscoveredPlaylistEpisodes = enabled
    }

    func playlistRowOptions(accountID: String) -> HomeLibraryListRowOptions {
        accounts[accountID]?.playlistRowOptions ?? HomeLibraryListRowOptions()
    }

    mutating func setPlaylistRowOptions(_ options: HomeLibraryListRowOptions, accountID: String) {
        accounts[accountID, default: AccountLayout()].playlistRowOptions = options
    }

    func discoversCollectionRows(accountID: String) -> Bool {
        accounts[accountID]?.discoversCollectionRows == true
    }

    mutating func setDiscoversCollectionRows(_ enabled: Bool, accountID: String) {
        accounts[accountID, default: AccountLayout()].discoversCollectionRows = enabled ? true : nil
    }

    func discoversPlaylistRows(accountID: String) -> Bool {
        accounts[accountID]?.discoversPlaylistRows ?? false
    }

    mutating func setDiscoversPlaylistRows(_ enabled: Bool, accountID: String) {
        accounts[accountID, default: AccountLayout()].discoversPlaylistRows = enabled
    }

    func discoversGenreRows(accountID: String) -> Bool {
        accounts[accountID]?.discoversGenreRows ?? isEnabled(row: Self.genres, accountID: accountID)
    }

    mutating func setDiscoversGenreRows(_ enabled: Bool, accountID: String) {
        accounts[accountID, default: AccountLayout()].discoversGenreRows = enabled
    }

    func customRows(accountID: String) -> [HomeCustomRow] {
        accounts[accountID]?.customRows ?? []
    }

    mutating func saveCustomRow(_ row: HomeCustomRow, accountID: String) {
        var rows = customRows(accountID: accountID)
        if let index = rows.firstIndex(where: { $0.id == row.id }) { rows[index] = row }
        else { rows.append(row) }
        accounts[accountID, default: AccountLayout()].customRows = rows
    }

    mutating func removeCustomRow(_ id: String, accountID: String) {
        accounts[accountID]?.customRows?.removeAll { $0.id == id }
        accounts[accountID]?.hidden.remove(id)
        accounts[accountID]?.order.removeAll { $0 == id }
    }

    func externalRows(accountID: String) -> [ExternalHomeRow] {
        accounts[accountID]?.externalRows ?? []
    }

    @discardableResult
    mutating func saveExternalRow(_ row: ExternalHomeRow, replacing original: ExternalHomeRow?, accountID: String) -> Bool {
        var rows = externalRows(accountID: accountID)
        if let original {
            guard row.id == original.id, let index = rows.firstIndex(of: original) else { return false }
            var edited = row
            edited.linkedMoonbaseSectionID = original.linkedMoonbaseSectionID
            rows[index] = edited
        } else {
            guard !rows.contains(where: { $0.id == row.id }) else { return false }
            rows.append(row)
            setEnabled(true, row: row.chart.homeRowID, accountID: accountID)
        }
        accounts[accountID, default: AccountLayout()].externalRows = rows
        return true
    }

    func ownedExternalRowReceipt(_ id: UUID, accountID: String) -> Data? {
        guard let row = externalRows(accountID: accountID).first(where: { $0.id == id }),
              let receipt = accounts[accountID]?.moonbaseExternalRowReceipts?[row.moonbaseSectionID.lowercased()],
              MoonbaseHomeSections.receipt(receipt, matches: row) else { return nil }
        return receipt
    }

    func canRemovePublishedExternalRow(_ id: UUID, accountID: String) -> Bool {
        ownedExternalRowReceipt(id, accountID: accountID) != nil
    }

    func linkedExternalRowOrder(accountID: String, companionURL: URL? = nil) -> [MoonbaseLinkedRowOrderEntry] {
        let local = externalRows(accountID: accountID)
        let byID = Dictionary(grouping: local, by: \.chart.homeRowID)
        return rows(defaults: local.map(\.chart.homeRowID), accountID: accountID).compactMap { id in
            guard let matches = byID[id], matches.count == 1, let row = matches.first,
                  isEnabled(row: id, accountID: accountID),
                  accounts[accountID]?.moonbaseExternalRowCompanions?[row.moonbaseSectionID.lowercased()] == companionURL,
                  let receipt = ownedExternalRowReceipt(row.id, accountID: accountID),
                  MoonbaseHomeSections.reorderRank(receipt, matching: row) != nil else { return nil }
            return MoonbaseLinkedRowOrderEntry(row: row, receipt: receipt)
        }
    }

    mutating func confirmLinkedExternalRow(_ row: ExternalHomeRow, replacing original: ExternalHomeRow,
                                           receipt: Data, accountID: String, companionURL: URL? = nil) -> Bool {
        var linked = row
        linked.linkedMoonbaseSectionID = original.linkedMoonbaseSectionID
        guard ownedExternalRowReceipt(original.id, accountID: accountID) != nil,
              MoonbaseHomeSections.receipt(receipt, matches: linked),
              saveExternalRow(linked, replacing: original, accountID: accountID) else { return false }
        let section = linked.moonbaseSectionID.lowercased()
        accounts[accountID]?.moonbaseExternalRowReceipts?[section] = receipt
        var companions = accounts[accountID]?.moonbaseExternalRowCompanions ?? [:]
        companions[section] = companionURL
        accounts[accountID]?.moonbaseExternalRowCompanions = companions.isEmpty ? nil : companions
        return true
    }

    @discardableResult
    mutating func removeExternalRow(_ id: UUID, accountID: String, includingMoonbase: Bool = false) -> Bool {
        guard let row = externalRows(accountID: accountID).first(where: { $0.id == id }) else { return false }
        let remote = row.moonbaseSectionID.lowercased()
        if includingMoonbase {
            guard let receipt = ownedExternalRowReceipt(id, accountID: accountID) else { return false }
            var removals = pendingMoonbaseExternalRemovals(accountID: accountID)
            removals[remote] = receipt
            accounts[accountID]?.pendingMoonbaseExternalRemovals = removals
        }
        var hidden = accounts[accountID]?.hiddenMoonbaseExternalRows ?? []
        hidden.insert(remote)
        accounts[accountID, default: AccountLayout()].hiddenMoonbaseExternalRows = hidden
        accounts[accountID]?.moonbaseExternalRowReceipts?[remote] = nil
        accounts[accountID]?.moonbaseExternalRowCompanions?[remote] = nil
        accounts[accountID]?.externalRows?.removeAll { $0.id == id }
        accounts[accountID]?.explicitlyEnabled?.remove(row.chart.homeRowID)
        accounts[accountID]?.order.removeAll { $0 == row.chart.homeRowID }
        return true
    }

    func pendingMoonbaseExternalRemovals(accountID: String) -> [String: Data] {
        accounts[accountID]?.pendingMoonbaseExternalRemovals ?? [:]
    }

    mutating func confirmMoonbaseExternalRemovals(_ confirmed: [String: Data], accountID: String) {
        var pending = pendingMoonbaseExternalRemovals(accountID: accountID)
        for (id, receipt) in confirmed where pending[id] == receipt { pending[id] = nil }
        accounts[accountID]?.pendingMoonbaseExternalRemovals = pending.isEmpty ? nil : pending
    }

    mutating func cancelMoonbaseExternalRemovals(accountID: String) {
        accounts[accountID]?.pendingMoonbaseExternalRemovals = nil
    }

    private func verifiedPeerPositions(in incoming: [MoonbaseHomeSections.ImportedRow], local: [ExternalHomeRow],
                                       accountID: String, companionURL: URL?) -> [Int] {
        let owned = linkedExternalRowOrder(accountID: accountID, companionURL: companionURL)
        let explicitOrder = Set(accounts[accountID]?.order ?? [])
        guard owned.count > 1, owned.allSatisfy({ !explicitOrder.contains($0.row.chart.homeRowID) }) else { return [] }

        let bySection = Dictionary(grouping: incoming) { $0.row.moonbaseSectionID.lowercased() }
        let ranked = owned.compactMap { entry -> (position: Int, rank: Int)? in
            guard let matches = bySection[entry.row.moonbaseSectionID.lowercased()], matches.count == 1,
                  let peer = matches.first, let proof = peer.receipt,
                  let rank = MoonbaseHomeSections.reorderRank(proof, matching: peer.row),
                  let position = local.firstIndex(where: { $0.id == entry.row.id }) else { return nil }
            return (position, rank)
        }
        guard ranked.count == owned.count, Set(ranked.map(\.rank)).count == ranked.count else { return [] }
        return ranked.sorted { $0.rank < $1.rank }.map(\.position)
    }

    mutating func importMoonbaseRows(_ incoming: [MoonbaseHomeSections.ImportedRow], accountID: String,
                                     companionURL: URL? = nil) -> Int {
        var local = externalRows(accountID: accountID)
        let peerPositions = verifiedPeerPositions(in: incoming, local: local, accountID: accountID, companionURL: companionURL)
        let hidden = accounts[accountID]?.hiddenMoonbaseExternalRows ?? []
        var receipts = accounts[accountID]?.moonbaseExternalRowReceipts ?? [:]
        var companions = accounts[accountID]?.moonbaseExternalRowCompanions ?? [:]
        var imported = 0
        for entry in incoming {
            let remote = entry.row.moonbaseSectionID
            let section = remote.lowercased()
            guard !hidden.contains(section) else { continue }
            let proof = entry.receipt.flatMap { MoonbaseHomeSections.receipt($0, matches: entry.row) ? $0 : nil }

            if let index = local.firstIndex(where: { $0.moonbaseSectionID.caseInsensitiveCompare(remote) == .orderedSame }) {
                guard let proof else { continue }
                let original = local[index]
                var linked = original
                linked.linkedMoonbaseSectionID = remote
                if !MoonbaseHomeSections.receipt(proof, matches: linked) {
                    // An unchanged local definition can adopt a peer edit from
                    // the same account's previously proven companion.
                    guard let previous = receipts[section], companions[section] == companionURL,
                          MoonbaseHomeSections.receipt(previous, matches: original),
                          var edited = try? ExternalHomeRow.Draft(entry.row).row(id: original.id) else { continue }
                    edited.linkedMoonbaseSectionID = remote
                    linked = edited
                }
                local[index] = linked
            } else {
                local.append(entry.row)
                setEnabled(entry.enabled, row: entry.row.chart.homeRowID, accountID: accountID)
                imported += 1
            }
            if let proof {
                receipts[section] = proof
                companions[section] = companionURL
            }
        }
        if !local.isEmpty {
            let rowsBeforeReordering = local
            for (slot, source) in zip(peerPositions.sorted(), peerPositions) {
                local[slot] = rowsBeforeReordering[source]
            }
            accounts[accountID, default: AccountLayout()].externalRows = local
            accounts[accountID]?.moonbaseExternalRowReceipts = receipts.isEmpty ? nil : receipts
            accounts[accountID]?.moonbaseExternalRowCompanions = companions.isEmpty ? nil : companions
        }
        return imported
    }

    func recommendations(accountID: String) -> HomeRecommendationOptions {
        accounts[accountID]?.recommendationOptions ?? HomeRecommendationOptions()
    }

    mutating func setRecommendations(_ options: HomeRecommendationOptions, accountID: String) {
        accounts[accountID, default: AccountLayout()].recommendationOptions = options
    }

    func rewatch(accountID: String) -> RewatchOptions {
        accounts[accountID]?.rewatchOptions ?? RewatchOptions()
    }

    mutating func setRewatch(_ options: RewatchOptions, accountID: String) {
        accounts[accountID, default: AccountLayout()].rewatchOptions = options
    }

    func releaseCalendar(accountID: String) -> HomeReleaseCalendarOptions {
        accounts[accountID]?.releaseCalendarOptions ?? HomeReleaseCalendarOptions()
    }

    mutating func setReleaseCalendar(_ options: HomeReleaseCalendarOptions, accountID: String) {
        accounts[accountID, default: AccountLayout()].releaseCalendarOptions = options
    }

    func canMergeUpcomingReleases(accountID: String) -> Bool {
        HomeReleaseSection.allCases.allSatisfy { isEnabled(row: $0.id, accountID: accountID) }
    }

    func isEnabled(row: String, accountID: String) -> Bool {
        if requiresOptIn(row) {
            return accounts[accountID]?.explicitlyEnabled?.contains(row) == true
        }
        return accounts[accountID]?.hidden.contains(row) != true
    }

    mutating func setEnabled(_ enabled: Bool, row: String, accountID: String) {
        if row == Self.seasonal && isEnabled(row: row, accountID: accountID) != enabled {
            queueSeasonalPreferences(.init(enabled: enabled), accountID: accountID)
        }
        if requiresOptIn(row) {
            var current = accounts[accountID, default: AccountLayout()].explicitlyEnabled ?? []
            if enabled { current.insert(row) } else { current.remove(row) }
            accounts[accountID, default: AccountLayout()].explicitlyEnabled = current
        } else if enabled {
            accounts[accountID, default: AccountLayout()].hidden.remove(row)
        } else {
            accounts[accountID, default: AccountLayout()].hidden.insert(row)
        }
    }

    mutating func editShelfVisibility(_ enabled: Bool, row: String, accountID: String) {
        var previous = accounts[accountID]?.shelfVisibilityBeforeEdits ?? [:]
        let original = accounts[accountID]?.shelfVisibilitySubmission?[row] ?? previous[row]
            ?? isEnabled(row: row, accountID: accountID)
        previous[row] = original == enabled ? nil : original
        setEnabled(enabled, row: row, accountID: accountID)
        accounts[accountID]?.shelfVisibilityBeforeEdits = previous.isEmpty ? nil : previous
    }

    func editedShelfVisibility(accountID: String) -> [String: Bool] {
        let previous = accounts[accountID]?.shelfVisibilityBeforeEdits ?? [:]
        return previous.reduce(into: [:]) { changes, entry in
            let enabled = isEnabled(row: entry.key, accountID: accountID)
            if entry.value != enabled { changes[entry.key] = enabled }
        }
    }

    mutating func clearShelfVisibilityEdits(matching values: [String: Bool], accountID: String) {
        guard var previous = accounts[accountID]?.shelfVisibilityBeforeEdits else { return }
        for (row, enabled) in values where isEnabled(row: row, accountID: accountID) == enabled { previous[row] = nil }
        accounts[accountID]?.shelfVisibilityBeforeEdits = previous.isEmpty ? nil : previous
    }

    func shelfVisibilitySubmission(accountID: String) -> [String: Bool]? {
        accounts[accountID]?.shelfVisibilitySubmission
    }

    mutating func setShelfVisibilitySubmission(_ values: [String: Bool]?, accountID: String) {
        accounts[accountID, default: AccountLayout()].shelfVisibilitySubmission = values
    }

    private func requiresOptIn(_ row: String) -> Bool {
        row == Self.resumeAudio || row == Self.genres || row == Self.studios || row == Self.recentlyReleased ||
            row == Self.seasonal || row == Self.onNow || row == Self.liveTV || row == SiloHomeRows.collectionsRowID || row.hasPrefix(SiloHomeRows.curatedPrefix) ||
            HomeCustomRow.isDiscoveredCollection(row) || row.hasPrefix(HomeCustomRow.discoveredPlaylistPrefix) ||
            row.hasPrefix(HomeCustomRow.discoveredGenrePrefix) || row.hasPrefix(SeerrManagedShelf.homeRowPrefix) ||
            row.hasPrefix(ExternalChart.homeRowPrefix) || HomeReleaseSection(rawValue: row) != nil || HomeGameShelf.containsRow(row) || HomeSupplement.allCases.contains { $0.id == row }
    }

    func allowsPeerHomeOrder(accountID: String) -> Bool {
        accounts[accountID]?.order.isEmpty != false
    }

    mutating func applyMoonbasePeerOrder(_ order: MoonbasePeerHomeOrder, endpoint: URL, defaults: [String], accountID: String) -> Bool {
        guard allowsPeerHomeOrder(accountID: accountID),
              canUseMoonbasePeerOrder(order, defaults: defaults, accountID: accountID) else { return false }
        let available = Set(defaults.filter { isEnabled(row: $0, accountID: accountID) })
        let received = Set(order.rows)
        let localMode = mergesContinueWatchingAndNextUp(accountID: accountID)
        if let previous = accounts[accountID]?.peerOrder, previous.endpoint == endpoint,
           !Set(previous.rowsForActivityMode(localMode)).intersection(available).isSubset(of: received) { return false }

        let before = rows(defaults: defaults, accountID: accountID, moonbaseOrderEndpoint: endpoint)
        accounts[accountID, default: AccountLayout()].peerOrder = PeerOrder(endpoint: endpoint, rows: order.rows,
                                                                          activityMerged: order.activityMerged)
        return rows(defaults: defaults, accountID: accountID, moonbaseOrderEndpoint: endpoint) != before
    }

    mutating func adoptMoonbasePeerOrder(_ order: MoonbasePeerHomeOrder, endpoint: URL, defaults: [String], accountID: String) -> Bool {
        guard !allowsPeerHomeOrder(accountID: accountID),
              canUseMoonbasePeerOrder(order, defaults: defaults, accountID: accountID) else { return false }
        let local = mergedOrder(defaults, accountID: accountID, moonbaseOrderEndpoint: endpoint)
        let adopted = Self.replacingParticipatingSlots(in: local, with: order.rows)
        guard adopted != local else { return false }
        accounts[accountID]?.order = adopted
        return true
    }

    private func canUseMoonbasePeerOrder(_ order: MoonbasePeerHomeOrder, defaults: [String], accountID: String) -> Bool {
        let available = Set(defaults.filter { isEnabled(row: $0, accountID: accountID) })
        let received = Set(order.rows)
        guard order.rows.count > 1, received.count == order.rows.count, received.isSubset(of: available) else { return false }
        guard received.contains(Self.resume) || received.contains(Self.nextUp) else { return true }
        let localMode = mergesContinueWatchingAndNextUp(accountID: accountID)
        return order.activityMerged == localMode && (!localMode || !received.contains(Self.nextUp))
    }

    mutating func move(row: String, aheadOf other: String?, defaults: [String], accountID: String,
                       moonbaseOrderEndpoint: URL? = nil) {
        let available = Set(defaults)
        guard available.contains(row), other != row,
              other.map({ available.contains($0) }) ?? true else { return }
        var order = mergedOrder(defaults, accountID: accountID, moonbaseOrderEndpoint: moonbaseOrderEndpoint).filter { $0 != row }
        order.insert(row, at: other.flatMap { order.firstIndex(of: $0) } ?? order.endIndex)
        accounts[accountID, default: AccountLayout()].order = order
    }

    mutating func move(row: String, after other: String, defaults: [String], accountID: String,
                       moonbaseOrderEndpoint: URL? = nil) {
        let remaining = rows(defaults: defaults, accountID: accountID, moonbaseOrderEndpoint: moonbaseOrderEndpoint)
            .filter { $0 != row }
        guard let anchor = remaining.firstIndex(of: other) else { return }
        move(row: row, aheadOf: remaining.dropFirst(anchor + 1).first, defaults: defaults, accountID: accountID,
             moonbaseOrderEndpoint: moonbaseOrderEndpoint)
    }

    func isPinned(libraryID: String, accountID: String) -> Bool {
        accounts[accountID]?.pinned.contains(libraryID) == true
    }

    func pinned(in libraries: [MediaItem], accountID: String) -> [MediaItem] {
        libraries.filter { isPinned(libraryID: $0.id, accountID: accountID) }
    }

    mutating func setPinned(_ pinned: Bool, libraryID: String, accountID: String) {
        if pinned {
            accounts[accountID, default: AccountLayout()].pinned.insert(libraryID)
        } else {
            accounts[accountID, default: AccountLayout()].pinned.remove(libraryID)
        }
    }

    mutating func reset(accountID: String, nextUpDefault: HomeNextUpWindow? = nil) {
        let pendingVisibility = shelfVisibilitySubmission(accountID: accountID)
        accounts[accountID] = nil
        if let nextUpDefault { setNextUpWindow(nextUpDefault, accountID: accountID) }
        if let pendingVisibility { setShelfVisibilitySubmission(pendingVisibility, accountID: accountID) }
    }

    private func mergedOrder(_ defaults: [String], accountID: String, moonbaseOrderEndpoint: URL?) -> [String] {
        var seen = Set<String>()
        let result = ((accounts[accountID]?.order ?? []) + defaults).filter { seen.insert($0).inserted }
        guard allowsPeerHomeOrder(accountID: accountID), let peer = accounts[accountID]?.peerOrder,
              peer.endpoint == moonbaseOrderEndpoint else { return result }

        let ordered = peer.rowsForActivityMode(mergesContinueWatchingAndNextUp(accountID: accountID))
            .filter { seen.contains($0) && isEnabled(row: $0, accountID: accountID) }
        return Self.replacingParticipatingSlots(in: result, with: ordered)
    }

    private static func replacingParticipatingSlots(in rows: [String], with ordered: [String]) -> [String] {
        var result = rows
        let participants = Set(ordered)
        let slots = result.indices.filter { participants.contains(result[$0]) }
        for (slot, row) in zip(slots, ordered) { result[slot] = row }
        return result
    }
}
