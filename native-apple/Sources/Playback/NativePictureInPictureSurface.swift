#if os(iOS)
import AVKit
import SwiftUI

enum PlaybackSurfaceInteraction {
    case videoTap
    case videoDoubleTap(PlaybackSkipDirection)
    case videoSpeedHold(Bool)
    case brightnessSwipeBegan(UIScreen)
    case brightnessSwipeMoved(CGFloat)
    case brightnessSwipeEnded
    case leavingPicture
    case controls
    case drag(Bool)
}

enum NativeVideoScrubPreview: Equatable {
    case full(CGImage)
    case compact(VideoTimelineCompactStoryboardFrame)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.full(lhs), .full(rhs)): lhs === rhs
        case let (.compact(lhs), .compact(rhs)): lhs == rhs
        default: false
        }
    }
}

private struct NativeVideoScrubPreviewCover: View {
    let preview: NativeVideoScrubPreview
    let overlayOrigin: CGPoint
    let onVisible: () -> Void

    var body: some View {
        switch preview {
        case .full(let image):
            VideoTimelineFullStoryboardCover(image: image, onVisible: onVisible)
        case .compact(let frame):
            GeometryReader { _ in
                frame.tiles(relativeTo: overlayOrigin, onVisible: onVisible)
            }
            .allowsHitTesting(false)
        }
    }
}

struct NativePictureInPictureSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    var videoFit = PlaybackVideoFit.fit
    var scrubPreview: NativeVideoScrubPreview?
    var onScrubPreviewVisible: (() -> Void)?
    var hidesPlaybackControls = false
    var allowsAutomaticPictureInPicture = false
    var allowsVideoDoubleTap = false
    var allowsVideoSpeedHold = false
    var allowsVideoBrightnessSwipe = false
    var onInteraction: ((PlaybackSurfaceInteraction) -> Void)?
    var onDisplayReadiness: ((Bool) -> Void)?

    static func isEligible(isAudio: Bool, synchronized: Bool) -> Bool {
        !isAudio && !synchronized
    }

    func makeController(coordinator: Coordinator? = nil) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.allowsPictureInPicturePlayback = true
        updateController(controller)
        controller.speeds = []
        coordinator?.onDisplayReadiness = onDisplayReadiness
        coordinator?.observeDisplayReadiness(of: controller, fit: videoFit)
        coordinator?.onInteraction = onInteraction
        coordinator?.allowsVideoDoubleTap = allowsVideoDoubleTap
        coordinator?.allowsVideoSpeedHold = allowsVideoSpeedHold
        coordinator?.allowsVideoBrightnessSwipe = allowsVideoBrightnessSwipe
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
        context.coordinator.allowsVideoDoubleTap = allowsVideoDoubleTap
        context.coordinator.allowsVideoSpeedHold = allowsVideoSpeedHold
        context.coordinator.allowsVideoBrightnessSwipe = allowsVideoBrightnessSwipe
        context.coordinator.onDisplayReadiness = onDisplayReadiness
        updateController(controller)
        context.coordinator.updateScrubPreview(scrubPreview, onVisible: onScrubPreviewVisible, in: controller)
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.removeScrubPreview()
    }

    func updateController(_ controller: AVPlayerViewController) {
        if controller.player !== player { controller.player = player }
        if controller.showsPlaybackControls == hidesPlaybackControls {
            controller.showsPlaybackControls = !hidesPlaybackControls
        }
        if controller.canStartPictureInPictureAutomaticallyFromInline != allowsAutomaticPictureInPicture {
            controller.canStartPictureInPictureAutomaticallyFromInline = allowsAutomaticPictureInPicture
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
        var allowsVideoDoubleTap = false {
            didSet { pictureDoubleTap?.isEnabled = allowsVideoDoubleTap }
        }
        var allowsVideoSpeedHold = false
        var allowsVideoBrightnessSwipe = false
        private weak var transportPan: UIPanGestureRecognizer?
        private var brightnessTouch = false
        private var brightnessDrag = false
        private weak var pictureSpeedHold: UILongPressGestureRecognizer?
        private weak var pictureDoubleTap: UITapGestureRecognizer?
        private var tapStartedOnControl = false
        private var scrubPreviewHost: UIHostingController<NativeVideoScrubPreviewCover>?

        func updateScrubPreview(_ preview: NativeVideoScrubPreview?, onVisible: (() -> Void)?, in controller: AVPlayerViewController) {
            guard let preview, let placement = controller.contentOverlayView else {
                removeScrubPreview()
                return
            }

            let origin = placement.convert(CGPoint.zero, to: nil)
            let cover = NativeVideoScrubPreviewCover(preview: preview, overlayOrigin: origin, onVisible: onVisible ?? {})
            if let host = scrubPreviewHost, host.view.superview === placement {
                if host.rootView.preview != preview || host.rootView.overlayOrigin != origin { host.rootView = cover }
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
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(transportDoubleTap))
            doubleTap.numberOfTapsRequired = 2
            doubleTap.isEnabled = allowsVideoDoubleTap
            pictureDoubleTap = doubleTap
            tap.require(toFail: doubleTap)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(transportDrag))
            transportPan = pan
            var recognizers: [UIGestureRecognizer] = [tap, doubleTap, pan]
            if UIDevice.current.userInterfaceIdiom == .phone {
                let speedHold = UILongPressGestureRecognizer(target: self, action: #selector(transportSpeedHold))
                pictureSpeedHold = speedHold
                recognizers.append(speedHold)
            }
            for recognizer in recognizers {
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
            guard gestureRecognizer is UITapGestureRecognizer || gestureRecognizer === pictureSpeedHold
                    || gestureRecognizer === transportPan else { return true }
            // A tap on AVKit's public UIKit controls renews the idle window.
            // A tap on the picture can toggle the action rows with the transport.
            var candidate = touch.view
            var startsOnControl = false
            while let view = candidate, view !== gestureRecognizer.view {
                if view is UIControl || view.accessibilityTraits.contains(.button) || view.accessibilityTraits.contains(.adjustable) {
                    startsOnControl = true
                    break
                }
                candidate = view.superview
            }
            if gestureRecognizer === transportPan {
                brightnessTouch = false
                if allowsVideoBrightnessSwipe, !startsOnControl, !UIAccessibility.isVoiceOverRunning,
                   let view = transportPan?.view {
                    let origin = touch.location(in: view)
                    let insets = view.window?.safeAreaInsets ?? .zero
                    brightnessTouch = origin.x < view.bounds.midX && origin.y >= max(insets.top, 48)
                        && origin.y <= view.bounds.height - max(insets.bottom, 48)
                }
                return true
            }
            if gestureRecognizer === pictureSpeedHold {
                return allowsVideoSpeedHold && !startsOnControl && !UIAccessibility.isVoiceOverRunning
            }
            if gestureRecognizer === pictureDoubleTap {
                return allowsVideoDoubleTap && !startsOnControl && !UIAccessibility.isVoiceOverRunning
            }
            tapStartedOnControl = startsOnControl
            return true
        }

        @objc private func transportTap() {
            onInteraction?(tapStartedOnControl ? .controls : .videoTap)
        }

        @objc private func transportDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard allowsVideoDoubleTap, let view = recognizer.view else { return }
            let direction: PlaybackSkipDirection = recognizer.location(in: view).x < view.bounds.midX ? .backward : .forward
            onInteraction?(.videoDoubleTap(direction))
        }

        @objc private func transportSpeedHold(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                if allowsVideoSpeedHold { onInteraction?(.videoSpeedHold(true)) }
            case .ended, .cancelled:
                onInteraction?(.videoSpeedHold(false))
            default:
                break
            }
        }

        @objc private func transportDrag(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            let movement = pan.translation(in: view)
            switch pan.state {
            case .began:
                let direction = movement == .zero ? pan.velocity(in: view) : movement
                if brightnessTouch, allowsVideoBrightnessSwipe, pan.numberOfTouches == 1,
                   abs(direction.y) > abs(direction.x), let window = view.window, window.isKeyWindow,
                   let scene = window.windowScene, scene.session.role == .windowApplication,
                   scene.activationState == .foregroundActive {
                    brightnessDrag = true
                    onInteraction?(.brightnessSwipeBegan(scene.screen))
                } else {
                    onInteraction?(.drag(true))
                }
            case .ended, .cancelled:
                if brightnessDrag {
                    brightnessDrag = false
                    onInteraction?(.brightnessSwipeEnded)
                } else {
                    onInteraction?(.drag(false))
                }
            default:
                break
            }
            if brightnessDrag, allowsVideoBrightnessSwipe, view.bounds.height > 0 {
                onInteraction?(.brightnessSwipeMoved(-movement.y / view.bounds.height))
            }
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

        func playerViewControllerWillStartPictureInPicture(_ controller: AVPlayerViewController) {
            onInteraction?(.leavingPicture)
        }

        func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
            if controller.viewIfLoaded?.window != nil { onInteraction?(.controls) }
        }
    }
}
#endif
