#if os(iOS)
import SwiftUI

struct JellyfinPlaylistBrowseOptions: Equatable {
    enum Order: String, CaseIterable {
        case playlistOrder, name, dateAdded, releaseDate, communityRating, criticRating, runtime, lastPlayed, playCount, random

        var title: LocalizedStringKey {
            switch self {
            case .playlistOrder: "Playlist Order"
            case .name: "Name"
            case .dateAdded: "Date Added"
            case .releaseDate: "Release Date"
            case .communityRating: "Community Rating"
            case .criticRating: "Critic Rating"
            case .runtime: "Runtime"
            case .lastPlayed: "Last Played"
            case .playCount: "Play Count"
            case .random: "Random"
            }
        }
    }

    var sort: Order = .playlistOrder
    var descending = false
    var playedStatus: LibraryBrowseFilters.PlayedStatus = .all
    var favoritesOnly = false
    var mediaType: String?
    var randomSeed: UInt64 = 42

    var hasFilters: Bool { playedStatus != .all || favoritesOnly || mediaType != nil }
    var isOriginalOrder: Bool { sort == .playlistOrder && !descending && !hasFilters }

    func displayedOrdinals(in items: [MediaItem]) -> [Int] {
        let eligible = items.indices.filter { includes(items[$0]) }
        switch sort {
        case .playlistOrder:
            return descending ? Array(eligible.reversed()) : eligible
        case .random:
            var generator = PlaylistRandom(seed: randomSeed)
            return eligible.shuffled(using: &generator)
        default:
            return eligible.sorted { a, b in
                let lhs = items[a]
                let rhs = items[b]
                let order = compare(lhs, rhs)
                if order != .orderedSame { return descending ? order == .orderedDescending : order == .orderedAscending }
                let names = Self.compare(lhs.name.lowercased(), rhs.name.lowercased())
                if names != .orderedSame { return descending ? names == .orderedDescending : names == .orderedAscending }
                return a < b
            }
        }
    }

    private func includes(_ item: MediaItem) -> Bool {
        if let mediaType, item.type != mediaType { return false }
        if favoritesOnly && item.userData?.isFavorite != true { return false }
        let played = item.userData?.played == true
        let hasProgress = (item.userData?.positionTicks ?? 0) > 0
        return switch playedStatus {
        case .all: true
        case .played: played
        case .unplayed: !played && !hasProgress
        case .inProgress: !played && hasProgress
        }
    }

    private func compare(_ lhs: MediaItem, _ rhs: MediaItem) -> ComparisonResult {
        switch sort {
        case .name:
            Self.compare(Self.sortName(lhs), Self.sortName(rhs))
        case .dateAdded:
            Self.compare(Self.date(lhs.dateCreated), Self.date(rhs.dateCreated))
        case .releaseDate:
            Self.compare(Self.date(lhs.premiereDate), Self.date(rhs.premiereDate))
        case .communityRating:
            Self.compare(lhs.communityRating ?? 0, rhs.communityRating ?? 0)
        case .criticRating:
            Self.compare(lhs.criticRating ?? 0, rhs.criticRating ?? 0)
        case .runtime:
            Self.compare(lhs.runtimeTicks ?? 0, rhs.runtimeTicks ?? 0)
        case .lastPlayed:
            Self.compare(lhs.userData?.lastPlayed ?? Self.epoch, rhs.userData?.lastPlayed ?? Self.epoch)
        case .playCount:
            Self.compare(lhs.userData?.playCount ?? 0, rhs.userData?.playCount ?? 0)
        case .playlistOrder, .random:
            .orderedSame
        }
    }

    private static func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        return lhs < rhs ? .orderedAscending : .orderedDescending
    }

    private static func sortName(_ item: MediaItem) -> String {
        (item.sortName.flatMap { $0.isEmpty ? nil : $0 } ?? item.name).lowercased()
    }

    private static let epoch = Date(timeIntervalSince1970: 0)

    private static func date(_ value: String?) -> Date {
        guard let value else { return epoch }
        let timestamp = value.count == 10 ? value + "T00:00:00Z" : value
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)) ?? epoch
    }

    private struct PlaylistRandom: RandomNumberGenerator {
        var seed: UInt64

        mutating func next() -> UInt64 {
            seed &+= 0x9E3779B97F4A7C15
            var value = seed
            value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
            value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
            return value ^ (value >> 31)
        }
    }
}

struct JellyfinPlaylistViewSettings: View {
    enum Panel: String, Identifiable {
        case sort, filter

        var id: Self { self }
    }

    @Environment(\.dismiss) private var dismiss
    let panel: Panel
    let mediaTypes: [String]
    @State var options: JellyfinPlaylistBrowseOptions
    let apply: (JellyfinPlaylistBrowseOptions) -> Bool

    var body: some View {
        NavigationStack {
            Form {
                if panel == .sort {
                    Section("Sort by") {
                        ForEach(JellyfinPlaylistBrowseOptions.Order.allCases, id: \.self) { sort in
                            choice(sort.title, selected: sort == options.sort, id: "sort." + sort.rawValue) {
                                options.sort = sort
                                if sort == .random { options.randomSeed = .random(in: UInt64.min...UInt64.max) }
                            }
                        }
                    }
                    if options.sort != .random {
                        Section("Direction") {
                            choice("Ascending", selected: !options.descending, id: "ascending") { options.descending = false }
                            choice("Descending", selected: options.descending, id: "descending") { options.descending = true }
                        }
                    }
                } else {
                    Section("Watch Status") {
                        ForEach(LibraryBrowseFilters.PlayedStatus.allCases) { status in
                            choice(title(status), selected: status == options.playedStatus, id: "status." + status.rawValue) {
                                options.playedStatus = status
                            }
                        }
                    }
                    Toggle("Favorites Only", isOn: $options.favoritesOnly)
                        .accessibilityIdentifier("playlist-view.favorites")
                    if mediaTypes.count > 1 {
                        Section("Media Type") {
                            choice("All Types", selected: options.mediaType == nil, id: "type.all") { options.mediaType = nil }
                            ForEach(mediaTypes, id: \.self) { type in
                                choice(mediaLabel(type), selected: options.mediaType == type, id: "type." + type) {
                                    options.mediaType = type
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(panel == .sort ? "Sort Playlist" : "Filter Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { if apply(options) { dismiss() } }
                }
            }
        }
    }

    private func choice(_ title: LocalizedStringKey, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("playlist-view." + id)
    }

    private func title(_ status: LibraryBrowseFilters.PlayedStatus) -> LocalizedStringKey {
        switch status {
        case .all: "All Titles"
        case .played: "Watched"
        case .unplayed: "Unwatched"
        case .inProgress: "In Progress"
        }
    }

    private func mediaLabel(_ type: String) -> LocalizedStringKey {
        switch type {
        case "Audio": "Songs"
        case "Movie": "Movies"
        case "Episode": "Episodes"
        case "MusicVideo": "Music Videos"
        default: LocalizedStringKey(type)
        }
    }
}
#endif
