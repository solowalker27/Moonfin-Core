import SwiftUI

enum NativeMediaBarActivation {
    enum Source {
        case featured, activity, libraryMovie, searchTVTitle
        #if os(iOS)
        case ownedJellyfinActivityEpisode
        #endif
        #if os(tvOS)
        case topShelf, homeCard
        #endif
    }

    static func showsVisibleActions(_ mode: NativeMediaBarMode) -> Bool {
        mode == .makd || mode == .bookshelf || mode == .gallery
    }

    static func playableItem(from slide: NativeMediaBarSlide, policy: KidsModePolicy) -> MediaItem? {
        guard let item = slide.localItem, allowsPlayback(item, source: .featured, policy: policy) else { return nil }
        return item
    }

    static func activityPlayableItem(_ item: MediaItem, policy: KidsModePolicy) -> MediaItem? {
        allowsPlayback(item, source: .activity, policy: policy) ? item : nil
    }

    #if os(tvOS)
    static func homePlayableItem(_ item: MediaItem, policy: KidsModePolicy) -> MediaItem? {
        allowsPlayback(item, source: .homeCard, policy: policy) ? item : nil
    }
    #endif

    static func libraryPlayableMovie(_ item: MediaItem, policy: KidsModePolicy) -> MediaItem? {
        allowsPlayback(item, source: .libraryMovie, policy: policy) ? item : nil
    }

    static func searchPlayableTVTitle(_ item: MediaItem, policy: KidsModePolicy) -> MediaItem? {
        allowsPlayback(item, source: .searchTVTitle, policy: policy) ? item : nil
    }

    private static func allowsPlayback(_ item: MediaItem, source: Source, policy: KidsModePolicy) -> Bool {
        guard !item.id.isEmpty, policy.allows(item), policy.allows(.play) else { return false }
        let isFeaturedType = ["Movie", "Series"].contains(item.type)
        switch source {
        case .featured: return isFeaturedType
        case .activity: return !policy.enabled && !item.isTrailer && (isFeaturedType || item.type == "Episode")
        #if os(iOS)
        case .ownedJellyfinActivityEpisode:
            return !policy.enabled && !item.isTrailer && EpisodeQueuePlanner.isEligible(item)
        #endif
        case .libraryMovie: return !policy.enabled && !item.isTrailer && item.type == "Movie"
        case .searchTVTitle:
            return !policy.enabled && !item.isTrailer && (item.type == "Series" || EpisodeQueuePlanner.isEligible(item))
        #if os(tvOS)
        case .topShelf: return !policy.enabled && JellyfinTVTopShelfSelection.offersPlay(for: item)
        case .homeCard: return !policy.enabled && !item.isTrailer && (item.type == "Movie" || item.type == "Episode")
        #endif
        }
    }

    @MainActor
    final class Intent: Hashable {
        nonisolated let identity = UUID()
        let item: MediaItem
        let accountID: String
        private let source: Source
        private let acceptsItem: @MainActor (MediaItem) -> Bool
        private let authorizes: @MainActor () -> Bool
        private var consumed = false

        init(item: MediaItem, accountID: String, source: Source = .featured,
             acceptsItem: @escaping @MainActor (MediaItem) -> Bool = { _ in true },
             authorizes: @escaping @MainActor () -> Bool = { true }) {
            self.item = item
            self.accountID = accountID
            self.source = source
            self.acceptsItem = acceptsItem
            self.authorizes = authorizes
        }

        nonisolated static func == (lhs: Intent, rhs: Intent) -> Bool { lhs.identity == rhs.identity }

        nonisolated func hash(into hasher: inout Hasher) { hasher.combine(identity) }

        #if os(iOS)
        var prefersSavedActivityOriginal: Bool { source == .ownedJellyfinActivityEpisode }
        var authorizesSavedActivityOriginal: Bool { prefersSavedActivityOriginal && authorizes() }
        #endif

        #if os(tvOS)
        var restoresHomeDetailsFocus: Bool { source == .activity || source == .homeCard }
        #endif

        func eligible(policy: KidsModePolicy) -> Bool {
            authorizes() && NativeMediaBarActivation.allowsPlayback(item, source: source, policy: policy)
        }

        func take(authorized candidate: MediaItem, accountID: String, policy: KidsModePolicy) -> Bool {
            guard !consumed, authorizes(), self.accountID == accountID, candidate.id == item.id, candidate.type == item.type, acceptsItem(candidate),
                  NativeMediaBarActivation.allowsPlayback(candidate, source: source, policy: policy) else { return false }
            consumed = true
            return true
        }

        func cancel(for itemID: String) {
            if item.id == itemID { consumed = true }
        }
    }
}

extension View {
    @ViewBuilder func featuredPlaybackAction(_ play: (() -> Void)?) -> some View {
        if let play {
            #if os(tvOS)
            self.onPlayPauseCommand(perform: play)
            #else
            self.contextMenu {
                Button("Play", systemImage: "play.fill", action: play)
                    .accessibilityIdentifier("home.mediaBar.play")
            }
            .accessibilityAction(named: Text("Play"), play)
            #endif
        } else {
            self
        }
    }
}

extension EnvironmentValues {
    @Entry var catalogPlayFromHome: (@MainActor (NativeMediaBarActivation.Intent) -> Void)? = nil
    @Entry var homePlaybackIntent: NativeMediaBarActivation.Intent? = nil
}
