#if os(iOS)
import AVKit
import SwiftUI

enum PlaybackSurfaceInteraction {
    case videoTap
    case controls
    case drag(Bool)
}

struct NativePictureInPictureSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    var videoFit = PlaybackVideoFit.fit
    var scrubPreviewImage: CGImage?
    var hidesPlaybackControls = false
    var onInteraction: ((PlaybackSurfaceInteraction) -> Void)?
    var onDisplayReadiness: ((Bool) -> Void)?

    static func isEligible(isAudio: Bool, synchronized: Bool) -> Bool {
        !isAudio && !synchronized
    }

    func makeController(coordinator: Coordinator? = nil) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        updateController(controller)
        controller.allowsPictureInPicturePlayback = true
        controller.speeds = []
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        coordinator?.onDisplayReadiness = onDisplayReadiness
        coordinator?.observeDisplayReadiness(of: controller, fit: videoFit)
        coordinator?.onInteraction = onInteraction
        if onInteraction != nil { coordinator?.observeInteraction(in: controller.view) }
        controller.delegate = coordinator
        return controller
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        makeController(coordinator: context.coordinator)
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.fit = videoFit
        context.coordinator.onInteraction = onInteraction
        context.coordinator.onDisplayReadiness = onDisplayReadiness
        updateController(controller)
        context.coordinator.updateScrubPreview(scrubPreviewImage, in: controller)
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.removeScrubPreview()
    }

    func updateController(_ controller: AVPlayerViewController) {
        if controller.player !== player { controller.player = player }
        if controller.showsPlaybackControls == hidesPlaybackControls {
            controller.showsPlaybackControls = !hidesPlaybackControls
        }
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
    final class Coordinator: NSObject, AVPlayerViewControllerDelegate, UIGestureRecognizerDelegate {
        var fit: PlaybackVideoFit = .fit
        var onInteraction: ((PlaybackSurfaceInteraction) -> Void)?
        var onDisplayReadiness: ((Bool) -> Void)?
        private var displayReadiness: NSKeyValueObservation?
        private var tapStartedOnControl = false
        private var scrubPreviewHost: UIHostingController<VideoTimelineFullStoryboardCover>?

        func updateScrubPreview(_ image: CGImage?, in controller: AVPlayerViewController) {
            guard let image, let placement = controller.contentOverlayView else {
                removeScrubPreview()
                return
            }

            let cover = VideoTimelineFullStoryboardCover(image: image, onVisible: {})
            if let host = scrubPreviewHost, host.view.superview === placement {
                if host.rootView.image !== image { host.rootView = cover }
                return
            }

            removeScrubPreview()
            // AVKit places this overlay below its controls and above the video.
            let host = UIHostingController(rootView: cover)
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            host.view.isUserInteractionEnabled = false
            host.view.translatesAutoresizingMaskIntoConstraints = false
            controller.addChild(host)
            placement.addSubview(host.view)
            NSLayoutConstraint.activate([
                host.view.leadingAnchor.constraint(equalTo: placement.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: placement.trailingAnchor),
                host.view.topAnchor.constraint(equalTo: placement.topAnchor),
                host.view.bottomAnchor.constraint(equalTo: placement.bottomAnchor),
            ])
            host.didMove(toParent: controller)
            scrubPreviewHost = host
        }

        func removeScrubPreview() {
            guard let host = scrubPreviewHost else { return }
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            scrubPreviewHost = nil
        }

        func observeInteraction(in view: UIView) {
            let tap = UITapGestureRecognizer(target: self, action: #selector(transportTap))
            let pan = UIPanGestureRecognizer(target: self, action: #selector(transportDrag))
            for recognizer in [tap as UIGestureRecognizer, pan] {
                recognizer.cancelsTouchesInView = false
                recognizer.delaysTouchesBegan = false
                recognizer.delaysTouchesEnded = false
                recognizer.delegate = self
                view.addGestureRecognizer(recognizer)
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer is UITapGestureRecognizer else { return true }
            // A tap on AVKit's public UIKit controls renews the idle window.
            // A tap on the picture can toggle the action rows with the transport.
            tapStartedOnControl = false
            var candidate = touch.view
            while let view = candidate, view !== gestureRecognizer.view {
                if view is UIControl || view.accessibilityTraits.contains(.button) || view.accessibilityTraits.contains(.adjustable) {
                    tapStartedOnControl = true
                    break
                }
                candidate = view.superview
            }
            return true
        }

        @objc private func transportTap() {
            onInteraction?(tapStartedOnControl ? .controls : .videoTap)
        }

        @objc private func transportDrag(_ pan: UIPanGestureRecognizer) {
            if pan.state == .began { onInteraction?(.drag(true)) }
            if pan.state == .ended || pan.state == .cancelled { onInteraction?(.drag(false)) }
        }

        func observeDisplayReadiness(of controller: AVPlayerViewController, fit: PlaybackVideoFit) {
            self.fit = fit
            displayReadiness = controller.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] controller, _ in
                Task { @MainActor [weak self, weak controller] in
                    guard let self, let controller else { return }
                    let ready = controller.isReadyForDisplay
                    self.onDisplayReadiness?(ready)
                    if ready {
                        // AVKit can ignore a gravity change before its first item has a visible frame.
                        NativePictureInPictureSurface.apply(self.fit, to: controller)
                    }
                }
            }
        }

        func playerViewController(_ controller: AVPlayerViewController,
                                  restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
            let restored = controller.viewIfLoaded?.window != nil
            if restored { onInteraction?(.controls) }
            completion(restored)
        }

        func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
            if controller.viewIfLoaded?.window != nil { onInteraction?(.controls) }
        }
    }
}
#endif
