#if os(tvOS)
import AVKit
import SwiftUI

// SwiftUI's VideoPlayer does not expose the Apple TV transport menu.
struct TVVideoPlaybackSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    let speeds: [PlaybackVideoSpeed]
    let selectedSpeed: PlaybackVideoSpeed
    let onSelectSpeed: (PlaybackVideoSpeed) -> Void
    var onOpenEpisodes: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        // Register Speed alongside other transport actions. AVKit can omit its built-in rate control on reopen.
        controller.speeds = []
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
        let coordinator = context.coordinator
        coordinator.onOpenEpisodes = onOpenEpisodes
        coordinator.onSelectSpeed = onSelectSpeed
        let configuration = MenuConfiguration(speeds: speeds, selectedSpeed: selectedSpeed,
                                              showsEpisodes: onOpenEpisodes != nil)
        guard coordinator.configuration != configuration else { return }
        coordinator.configuration = configuration

        var items: [UIMenuElement] = []
        if configuration.showsEpisodes {
            items.append(UIAction(title: String(localized: "Episodes"), image: UIImage(systemName: "rectangle.stack.badge.play"),
                                  identifier: UIAction.Identifier("playback.episodes.open")) { [weak coordinator] _ in
                coordinator?.onOpenEpisodes?()
            })
        }
        if configuration.speeds.count > 1 {
            let choices = configuration.speeds.map { speed in
                UIAction(title: speed.title, state: speed == configuration.selectedSpeed ? .on : .off) { [weak coordinator] _ in
                    coordinator?.onSelectSpeed?(speed)
                }
            }
            items.append(UIMenu(title: String(localized: "Playback Speed"), image: UIImage(systemName: "speedometer"),
                                identifier: UIMenu.Identifier("playback.speed"), options: .singleSelection,
                                children: choices))
        }
        controller.transportBarCustomMenuItems = items
    }

    struct MenuConfiguration: Equatable {
        let speeds: [PlaybackVideoSpeed]
        let selectedSpeed: PlaybackVideoSpeed
        let showsEpisodes: Bool
    }

    @MainActor
    final class Coordinator {
        var configuration: MenuConfiguration?
        var onOpenEpisodes: (() -> Void)?
        var onSelectSpeed: ((PlaybackVideoSpeed) -> Void)?
    }
}
#endif
