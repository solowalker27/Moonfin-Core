#if os(iOS)
import AVKit
import SwiftUI

struct NativePictureInPictureSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    var videoFit = PlaybackVideoFit.fit

    static func isEligible(isAudio: Bool, synchronized: Bool) -> Bool {
        !isAudio && !synchronized
    }

    func makeController(coordinator: Coordinator? = nil) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        updateController(controller)
        controller.allowsPictureInPicturePlayback = true
        controller.speeds = []
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        coordinator?.observeDisplayReadiness(of: controller, fit: videoFit)
        controller.delegate = coordinator
        return controller
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        makeController(coordinator: context.coordinator)
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.fit = videoFit
        updateController(controller)
    }

    func updateController(_ controller: AVPlayerViewController) {
        if controller.player !== player { controller.player = player }
        Self.apply(videoFit, to: controller)
    }

    private static func apply(_ fit: PlaybackVideoFit, to controller: AVPlayerViewController) {
        if controller.videoGravity != fit.gravity {
            controller.loadViewIfNeeded()
            controller.videoGravity = fit.gravity
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        var fit: PlaybackVideoFit = .fit
        private var displayReadiness: NSKeyValueObservation?

        func observeDisplayReadiness(of controller: AVPlayerViewController, fit: PlaybackVideoFit) {
            self.fit = fit
            displayReadiness = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] controller, change in
                guard change.newValue == true else { return }
                Task { @MainActor [weak self, weak controller] in
                    guard let self, let controller else { return }
                    // AVKit can ignore a gravity change before its first item has a visible frame.
                    NativePictureInPictureSurface.apply(self.fit, to: controller)
                }
            }
        }

        func playerViewController(_ controller: AVPlayerViewController,
                                  restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
            completion(controller.viewIfLoaded?.window != nil)
        }
    }
}
#endif
