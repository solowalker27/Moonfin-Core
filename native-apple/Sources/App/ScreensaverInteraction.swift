import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

struct ScreensaverInteraction: UIViewRepresentable {
    let activity: () -> Void

    func makeUIView(context: Context) -> Attachment {
        let view = Attachment()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.activity = activity
        return view
    }

    func updateUIView(_ view: Attachment, context: Context) {
        view.activity = activity
    }

    static func dismantleUIView(_ view: Attachment, coordinator: ()) {
        view.detach()
    }

    final class Attachment: UIView {
        var activity: (() -> Void)?
        private var recognizer: PassiveActivityRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            let recognizer = PassiveActivityRecognizer { [weak self] in self?.activity?() }
            self.recognizer = recognizer
            window.addGestureRecognizer(recognizer)
        }

        func detach() {
            guard let recognizer else { return }
            recognizer.view?.removeGestureRecognizer(recognizer)
            self.recognizer = nil
        }
    }
}

private final class PassiveActivityRecognizer: UIGestureRecognizer {
    private let activity: () -> Void
    private var lastActivity: TimeInterval = -.infinity

    init(activity: @escaping () -> Void) {
        self.activity = activity
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        #if os(tvOS)
        let presses: [UIPress.PressType] = [
            .upArrow, .downArrow, .leftArrow, .rightArrow, .select, .menu, .playPause, .pageUp, .pageDown
        ]
        allowedPressTypes = presses.map { NSNumber(value: $0.rawValue) }
        #endif
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { record(force: true) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { record() }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        record(force: true)
        state = .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) { record(force: true) }
    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent) { record() }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        record(force: true)
        state = .failed
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) { state = .failed }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    private func record(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastActivity >= 0.25 else { return }
        lastActivity = now
        activity()
    }
}
