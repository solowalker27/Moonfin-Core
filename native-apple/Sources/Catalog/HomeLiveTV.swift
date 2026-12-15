import SwiftUI

enum HomeLiveTV {
    struct Scope: Hashable {
        let session: ServerSession
        let profileRevision: UUID

        func hash(into hasher: inout Hasher) {
            hasher.combine(profileRevision)
        }
    }

    struct Options: Equatable {
        let showsHub: Bool
        let showsStandalone: Bool

        var isEnabled: Bool { showsHub || showsStandalone }
        var showsBundledOnNow: Bool { showsHub && !showsStandalone }
    }

    struct Snapshot {
        let channels: [LiveTVItem]
        let cards: [HomeOnNow.Card]

        func favorites(order: LiveTVChannelSort) -> [LiveTVItem] {
            order.ordered(channels.filter(\.isFavorite))
        }
    }

    enum Availability: Equatable {
        case unavailable, lineup, airing

        var hasLineup: Bool { self != .unavailable }
    }

    enum Watch: Hashable {
        case airing(HomeOnNow.Selection)
        case favorite(Scope, channelID: String)

        var scope: Scope {
            switch self {
            case .airing(let selection): selection.scope
            case .favorite(let scope, _): scope
            }
        }

        func isEnabled(in options: Options) -> Bool {
            switch self {
            case .airing: options.isEnabled
            case .favorite: options.showsHub
            }
        }
    }

    enum WatchUnavailable: Error {
        case profile, lineup
    }

    @MainActor
    static func scope(session: ServerSession?, accounts: Accounts) -> Scope? {
        guard let session, accounts.active == session, !accounts.kidsMode.isEnabled,
              HomeOnNow.supports(session.kind), !session.token.isEmpty else { return nil }
        return Scope(session: session, profileRevision: accounts.activeProfileRevision)
    }

    @MainActor
    static func availability(
        authorized: () -> Bool, hasLineup: () async throws -> Bool, hasAiring: () async throws -> Bool
    ) async -> Availability {
        guard !Task.isCancelled, authorized(), (try? await hasLineup()) == true,
              !Task.isCancelled, authorized() else { return .unavailable }
        let airing = (try? await hasAiring()) == true
        guard !Task.isCancelled, authorized() else { return .unavailable }
        return airing ? .airing : .lineup
    }

    @MainActor
    static func snapshot(
        options: Options, authorized: () -> Bool,
        channels: () async throws -> [LiveTVItem], programs: () async throws -> [LiveTVProgram],
        now: () -> Date = { .now }
    ) async -> Snapshot? {
        guard options.isEnabled, !Task.isCancelled, authorized() else { return nil }
        let received = (try? await channels()) ?? []
        guard !Task.isCancelled, authorized() else { return nil }
        let lineup = uniqueChannels(received)
        guard !lineup.isEmpty else { return Snapshot(channels: [], cards: []) }
        let recommendations = (try? await programs()) ?? []
        guard !Task.isCancelled, authorized() else { return nil }
        return Snapshot(channels: lineup, cards: HomeOnNow.cards(channels: lineup, recommendations: recommendations, at: now()))
    }

    @MainActor
    static func validatedFavorite(
        _ channelID: String, authorized: () -> Bool, channels: () async throws -> [LiveTVItem]
    ) async throws -> LiveTVItem {
        try Task.checkCancellation()
        guard authorized() else { throw WatchUnavailable.profile }
        let lineup = try await channels()
        try Task.checkCancellation()
        guard authorized() else { throw WatchUnavailable.profile }
        guard let channel = uniqueChannels(lineup).first(where: { $0.id == channelID }), channel.isFavorite else {
            throw WatchUnavailable.lineup
        }
        return channel
    }

    private static func uniqueChannels(_ channels: [LiveTVItem]) -> [LiveTVItem] {
        let grouped = Dictionary(grouping: channels, by: \.id)
        return channels.filter { !$0.id.isEmpty && grouped[$0.id]?.count == 1 }
    }
}

enum LiveTVChannelSort: String, CaseIterable, Codable, Identifiable {
    case number, name, favoritesFirst

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .number: LocalizedStringResource("Channel Number")
        case .name: LocalizedStringResource("Name")
        case .favoritesFirst: LocalizedStringResource("Favorites First")
        }
    }

    func ordered(_ channels: [LiveTVItem]) -> [LiveTVItem] {
        let indexed = channels.map { (channel: $0, number: Self.segments($0.channelNumber), name: $0.name.lowercased()) }
        return indexed.sorted { lhs, rhs in
            if self == .favoritesFirst, lhs.channel.isFavorite != rhs.channel.isFavorite {
                return lhs.channel.isFavorite
            }
            if self != .name, let ascending = Self.byNumber(lhs.number, rhs.number) { return ascending }
            return lhs.name < rhs.name
        }.map { $0.channel }
    }

    private static func byNumber(_ lhs: [Int]?, _ rhs: [Int]?) -> Bool? {
        switch (lhs, rhs) {
        case (.some(let left), .some(let right)):
            for index in 0..<max(left.count, right.count) {
                let a = index < left.count ? left[index] : 0
                let b = index < right.count ? right[index] : 0
                if a != b { return a < b }
            }
            return nil
        case (.some, .none): return true
        case (.none, .some): return false
        case (.none, .none): return nil
        }
    }

    private static func segments(_ number: String?) -> [Int]? {
        guard let number else { return nil }
        let parts = number.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        let values = parts.compactMap { Int($0) }
        return !values.isEmpty && values.count == parts.count ? values : nil
    }
}

struct LiveTVChannelSortPreferences {
    static let storageKey = "liveTVChannelOrderByAccount"
    private var profiles: [String: String]

    init(data: Data = Data()) {
        profiles = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(profiles)) ?? Data() }

    func order(for accountID: String) -> LiveTVChannelSort {
        profiles[accountID].flatMap(LiveTVChannelSort.init(rawValue:)) ?? .number
    }

    mutating func set(_ order: LiveTVChannelSort, for accountID: String) { profiles[accountID] = order.rawValue }
}

struct HomeLiveTVHub: View {
    let client: LiveTVClient
    let authorized: () -> Bool
    let play: (_ item: LiveTVItem, _ isLive: Bool, _ resumeTicks: Int64) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Live TV")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 126), spacing: CatalogLayout.spacing)],
                      alignment: .leading, spacing: CatalogLayout.spacing) {
                ForEach(LiveTVDestination.allCases) { destination in
                    NavigationLink {
                        if authorized() {
                            LiveTVDestinationView(destination: destination, client: client,
                                                  authorizesFilteredChannelWatch: authorized) { item, isLive, resumeTicks in
                                if authorized() { play(item, isLive, resumeTicks) }
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: destination.icon)
                                .font(.title3)
                                .accessibilityHidden(true)
                            Text(destination.title).font(.callout.weight(.medium))
                        }
                        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                        .padding(8)
                    }
                    #if os(tvOS)
                    .buttonStyle(.card)
                    #else
                    .buttonStyle(.bordered)
                    #endif
                    .accessibilityIdentifier("home.liveTV.link." + destination.rawValue)
                }
            }
        }
        .padding(.horizontal, CatalogLayout.inset)
        #if os(tvOS)
        .focusSection()
        #endif
    }
}

struct HomeFavoriteChannelsShelf: View {
    let channels: [LiveTVItem]
    let client: LiveTVClient
    let watching: Bool
    let watch: (LiveTVItem) -> Void

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Favorite Channels")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, CatalogLayout.inset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                    ForEach(channels) { channel in
                        Button { watch(channel) } label: { card(channel) }
                            #if os(tvOS)
                            .buttonStyle(.card)
                            #else
                            .buttonStyle(.plain)
                            #endif
                            .disabled(watching)
                            .accessibilityLabel(channel.label)
                            .accessibilityHint("Watch Live")
                            .accessibilityIdentifier("home.liveTV.favorite." + channel.id)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, CatalogLayout.inset)
                #if os(tvOS)
                .padding(.vertical, 10)
                #endif
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private func card(_ channel: LiveTVItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LiveTVChannelLogo(url: client.channelArtwork(channel))
            Text(channel.label)
                .font(.headline)
                .lineLimit(2)
        }
        .frame(width: CatalogLayout.wideShelfWidth(sizeClass), alignment: .leading)
    }
}

struct LiveTVChannelLogo: View {
    let url: URL?
    var height: CGFloat = 78

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit().padding(12)
            } else {
                Image(systemName: "tv").font(.title2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(.quaternary, in: .rect(cornerRadius: 13))
        .accessibilityHidden(true)
    }
}
