#if os(iOS)
import AVKit
import SwiftUI

struct NativePictureInPictureSurface: UIViewControllerRepresentable {
    let player: AVPlayer

    static func isEligible(isAudio: Bool, synchronized: Bool) -> Bool {
        !isAudio && !synchronized
    }

    func makeController() -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        return controller
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = makeController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        func playerViewController(_ controller: AVPlayerViewController,
                                  restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
            completion(controller.viewIfLoaded?.window != nil)
        }
    }
}
#endif
