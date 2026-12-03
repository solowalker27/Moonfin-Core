import Foundation
import SwiftUI

enum ComicReadingAction: Equatable {
    case previousPage
    case nextPage
    case toggleControls

    static func tap(x: CGFloat, width: CGFloat, rightToLeft: Bool, zoom: Double) -> Self {
        let edge = width * 0.3
        guard width > 0, zoom <= 1.01 else { return .toggleControls }
        if x < edge { return horizontal(left: true, rightToLeft: rightToLeft) }
        if x > width - edge { return horizontal(left: false, rightToLeft: rightToLeft) }
        return .toggleControls
    }

    static func horizontal(left: Bool, rightToLeft: Bool) -> Self {
        left == rightToLeft ? .nextPage : .previousPage
    }

    static func key(_ key: KeyEquivalent, rightToLeft: Bool, controlsVisible: Bool) -> Self? {
        switch key {
        case .leftArrow: horizontal(left: true, rightToLeft: rightToLeft)
        case .rightArrow: horizontal(left: false, rightToLeft: rightToLeft)
        case .pageUp: .previousPage
        case .pageDown, .space: .nextPage
        case .return, KeyEquivalent("\n"), KeyEquivalent("\u{3}"):
            .toggleControls
        case .upArrow, .downArrow: controlsVisible ? nil : .toggleControls
        case .escape: controlsVisible ? .toggleControls : nil
        default: nil
        }
    }
}

struct ComicControlsVisibility {
    private(set) var isVisible = true
    private var lastActivity: ContinuousClock.Instant

    init(now: ContinuousClock.Instant = .now) { lastActivity = now }

    mutating func registerActivity(at now: ContinuousClock.Instant = .now) { lastActivity = now }

    mutating func reveal(at now: ContinuousClock.Instant = .now) {
        isVisible = true
        registerActivity(at: now)
    }

    mutating func toggle(at now: ContinuousClock.Instant = .now) {
        isVisible.toggle()
        registerActivity(at: now)
    }

    func deadline(autoHide: Bool, heldOpen: Bool) -> ContinuousClock.Instant? {
        guard isVisible, autoHide, !heldOpen else { return nil }
        return lastActivity + .seconds(4)
    }

    @discardableResult mutating func hideIfIdle(at now: ContinuousClock.Instant = .now, autoHide: Bool, heldOpen: Bool) -> Bool {
        guard let deadline = deadline(autoHide: autoHide, heldOpen: heldOpen), now >= deadline else { return false }
        isVisible = false
        return true
    }
}
