import SwiftUI

enum NativeMediaBarActivation {
    static func showsVisibleActions(_ mode: NativeMediaBarMode) -> Bool {
        mode == .makd || mode == .bookshelf || mode == .gallery
    }

    static func playableItem(from slide: NativeMediaBarSlide, policy: KidsModePolicy) -> MediaItem? {
        guard let item = slide.localItem, !item.id.isEmpty, ["Movie", "Series"].contains(item.type),
              policy.allows(item), policy.allows(.play) else { return nil }
        return item
    }

    @MainActor
    final class Intent: Hashable {
        nonisolated let identity = UUID()
        let item: MediaItem
        let accountID: String
        private var consumed = false

        init(item: MediaItem, accountID: String) {
            self.item = item
            self.accountID = accountID
        }

        nonisolated static func == (lhs: Intent, rhs: Intent) -> Bool { lhs.identity == rhs.identity }

        nonisolated func hash(into hasher: inout Hasher) { hasher.combine(identity) }

        func take(authorized candidate: MediaItem, accountID: String, policy: KidsModePolicy) -> Bool {
            guard !consumed, self.accountID == accountID, candidate.id == item.id, candidate.type == item.type,
                  NativeMediaBarActivation.playableItem(from: .local(candidate), policy: policy) != nil else { return false }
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
    @Entry var catalogPlayFeatured: (@MainActor (NativeMediaBarActivation.Intent) -> Void)? = nil
    @Entry var featuredMediaBarPlaybackIntent: NativeMediaBarActivation.Intent? = nil
}
