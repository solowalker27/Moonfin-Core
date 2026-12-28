#if os(iOS)
import SwiftUI

@MainActor @Observable
final class PlaybackLandscapeLock {
    // A scene can present multiple windows. Only the attached fullscreen player's owner
    // can claim or clear its supported-orientation override.
    private static let owners = NSMapTable<UIWindowScene, PlaybackLandscapeLock>(
        keyOptions: .weakMemory, valueOptions: .weakMemory
    )

    @ObservationIgnored private weak var anchor: UIView?
    @ObservationIgnored private weak var window: UIWindow?
    @ObservationIgnored private var origin: UIInterfaceOrientationMask?
    @ObservationIgnored private var restoresOrigin = false
    @ObservationIgnored private var requestID = UUID()
    private(set) var isAvailable = false
    private(set) var isLocked = false
    var error: String?

    static func supportedOrientations(in scene: UIWindowScene?) -> UIInterfaceOrientationMask {
        if let scene, owners.object(forKey: scene) != nil { return .landscape }
        return (scene?.traitCollection.userInterfaceIdiom ?? UIDevice.current.userInterfaceIdiom) == .pad
            ? .all : .allButUpsideDown
    }

    func attach(_ view: UIView) {
        guard let window = view.window, let scene = window.windowScene else {
            detach(view)
            return
        }
        if self.window !== window {
            if let anchor { detach(anchor) }
            self.window = window
            origin = mask(for: scene.effectiveGeometry.interfaceOrientation)
        }
        anchor = view
        isAvailable = true
    }

    func detach(_ view: UIView) {
        guard anchor === view else { return }
        if let window, let scene = window.windowScene {
            let owner = Self.owners.object(forKey: scene)
            if owner === self {
                Self.owners.removeObject(forKey: scene)
                invalidateOrientations(in: window)
            }
            if restoresOrigin, owner == nil || owner === self, let origin,
               origin != mask(for: scene.effectiveGeometry.interfaceOrientation) {
                invalidateOrientations(in: window)
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: origin))
            }
        }
        requestID = UUID()
        origin = nil
        restoresOrigin = false
        anchor = nil
        window = nil
        isAvailable = false
        isLocked = false
        error = nil
    }

    func toggle() {
        guard let window, let scene = window.windowScene, anchor?.window === window else { return }
        let previouslyRestoredOrigin = restoresOrigin
        if isLocked {
            guard Self.owners.object(forKey: scene) === self else { return }
            Self.owners.removeObject(forKey: scene)
            isLocked = false
        } else {
            guard Self.owners.object(forKey: scene) == nil else { return }
            Self.owners.setObject(self, forKey: scene)
            isLocked = true
            restoresOrigin = true
        }

        let attempt = UUID()
        requestID = attempt
        invalidateOrientations(in: window)
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: Self.supportedOrientations(in: scene))) { [weak self] error in
            Task { @MainActor in
                guard let self, self.requestID == attempt, self.window === window else { return }
                if Self.owners.object(forKey: scene) === self {
                    Self.owners.removeObject(forKey: scene)
                    self.invalidateOrientations(in: window)
                }
                self.isLocked = false
                self.restoresOrigin = previouslyRestoredOrigin
                self.error = error.localizedDescription
            }
        }
    }

    private func invalidateOrientations(in window: UIWindow) {
        var controller = window.rootViewController
        while let presented = controller?.presentedViewController { controller = presented }
        controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    private func mask(for orientation: UIInterfaceOrientation) -> UIInterfaceOrientationMask? {
        switch orientation {
        case .portrait: .portrait
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        default: nil
        }
    }
}

@available(iOS 27.0, *)
@MainActor
final class PlaybackOrientationSceneDelegate: NSObject, UIWindowSceneDelegate {
    func supportedInterfaceOrientations(for windowScene: UIWindowScene) -> UIInterfaceOrientationMask {
        PlaybackLandscapeLock.supportedOrientations(in: windowScene)
    }
}

struct PlaybackLandscapeWindowAnchor: UIViewRepresentable {
    let lock: PlaybackLandscapeLock

    func makeUIView(context: Context) -> Anchor { Anchor(lock: lock) }
    func updateUIView(_ view: Anchor, context: Context) { }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) {
        view.disconnect()
    }

    final class Anchor: UIView {
        private var lock: PlaybackLandscapeLock?

        init(lock: PlaybackLandscapeLock) {
            self.lock = lock
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Use init(lock:)") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lock?.attach(self)
            }
        }

        func disconnect() {
            let owner = lock
            lock = nil
            if let owner {
                Task { @MainActor in owner.detach(self) }
            }
        }
    }
}
#endif
