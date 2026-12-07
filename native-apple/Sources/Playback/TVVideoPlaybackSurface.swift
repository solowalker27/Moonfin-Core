#if os(tvOS)
import AVKit
import SwiftUI

// SwiftUI's VideoPlayer does not expose AVKit's configurable transport speeds.
struct TVVideoPlaybackSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    let speeds: [PlaybackVideoSpeed]
    var onOpenEpisodes: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
        let coordinator = context.coordinator
        coordinator.onOpenEpisodes = onOpenEpisodes
        if onOpenEpisodes == nil {
            if !controller.transportBarCustomMenuItems.isEmpty { controller.transportBarCustomMenuItems = [] }
        } else if controller.transportBarCustomMenuItems.isEmpty {
            controller.transportBarCustomMenuItems = [
                UIAction(title: String(localized: "Episodes"), image: UIImage(systemName: "rectangle.stack.badge.play"),
                         identifier: UIAction.Identifier("playback.episodes.open")) { [weak coordinator] _ in
                    coordinator?.onOpenEpisodes?()
                }
            ]
        }
        if controller.speeds.map(\.rate) != speeds.map(\.rawValue) {
            controller.speeds = speeds.map { AVPlaybackSpeed(rate: $0.rawValue, localizedName: $0.title) }
        }
    }

    @MainActor
    final class Coordinator {
        var onOpenEpisodes: (() -> Void)?
    }
}
#endif
