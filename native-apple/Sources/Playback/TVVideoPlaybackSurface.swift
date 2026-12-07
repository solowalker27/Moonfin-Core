#if os(tvOS)
import AVKit
import SwiftUI

// SwiftUI's VideoPlayer does not expose AVKit's configurable transport speeds.
struct TVVideoPlaybackSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    let speeds: [PlaybackVideoSpeed]

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
        if controller.speeds.map(\.rate) != speeds.map(\.rawValue) {
            controller.speeds = speeds.map { AVPlaybackSpeed(rate: $0.rawValue, localizedName: $0.title) }
        }
    }
}
#endif
