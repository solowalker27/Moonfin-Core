import Foundation

struct NativeTouchGameHitTargets: Equatable {
    private static let directions: [NativeGameButton] = [.up, .down, .left, .right]
    let frames: [NativeGameButton: CGRect]

    private var directionBounds: CGRect {
        Self.directions.compactMap { frames[$0] }.reduce(.null) { $0.union($1) }
    }

    func button(at point: CGPoint) -> NativeGameButton? {
        frames.first { button, frame in !Self.directions.contains(button) && frame.contains(point) }?.key
    }

    func isInsideDirectionalPad(_ point: CGPoint) -> Bool {
        let bounds = directionBounds
        guard !bounds.isNull else { return false }
        return distance(from: point, toCenterOf: bounds) <= max(bounds.width, bounds.height) / 2
    }

    func directionMask(at point: CGPoint) -> UInt16 {
        let bounds = directionBounds
        guard !bounds.isNull else { return 0 }
        let distance = distance(from: point, toCenterOf: bounds)
        let deadZone = max(bounds.width, bounds.height) * 0.09
        guard distance > deadZone else { return 0 }
        let dx = (point.x - bounds.midX) / distance
        let dy = (point.y - bounds.midY) / distance
        let diagonalThreshold: CGFloat = 0.3827
        var mask: UInt16 = 0
        if dx > diagonalThreshold { mask |= NativeGameButton.right.mask }
        if dx < -diagonalThreshold { mask |= NativeGameButton.left.mask }
        if dy > diagonalThreshold { mask |= NativeGameButton.down.mask }
        if dy < -diagonalThreshold { mask |= NativeGameButton.up.mask }
        return mask
    }

    private func distance(from point: CGPoint, toCenterOf bounds: CGRect) -> CGFloat {
        hypot(point.x - bounds.midX, point.y - bounds.midY)
    }
}

struct NativeTouchGameInput<ID: Hashable> {
    private struct Contact {
        let ownsDirection: Bool
        let mask: UInt16
    }

    private var contacts: [ID: Contact] = [:]

    var mask: UInt16 { contacts.values.reduce(0) { $0 | $1.mask } }

    mutating func move(_ id: ID, to location: CGPoint, targets: NativeTouchGameHitTargets) {
        if contacts[id]?.ownsDirection == true {
            contacts[id] = Contact(ownsDirection: true, mask: targets.directionMask(at: location))
        } else if let button = targets.button(at: location) {
            contacts[id] = Contact(ownsDirection: false, mask: button.mask)
        } else if targets.isInsideDirectionalPad(location) {
            contacts[id] = Contact(ownsDirection: true, mask: targets.directionMask(at: location))
        } else {
            contacts[id] = nil
        }
    }

    mutating func end(_ id: ID) { contacts[id] = nil }

    mutating func reset() { contacts.removeAll() }
}
