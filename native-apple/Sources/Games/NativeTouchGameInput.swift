import Foundation

struct NativeTouchGameHitTargets: Equatable {
    private static let directions: [NativeGameButton] = [.up, .down, .left, .right]
    var frames: [NativeGameButton: CGRect]
    var stickFrames: [GameAnalogSide: CGRect] = [:]

    private var directionBounds: CGRect {
        Self.directions.compactMap { frames[$0] }.reduce(.null) { $0.union($1) }
    }

    func button(at point: CGPoint) -> NativeGameButton? {
        frames.first { button, frame in !Self.directions.contains(button) && frame.contains(point) }?.key
    }

    func stick(at point: CGPoint) -> GameAnalogSide? {
        stickFrames.first { $0.value.contains(point) }?.key
    }

    func stickAxes(for side: GameAnalogSide, at point: CGPoint) -> GameAnalogAxes {
        guard let bounds = stickFrames[side] else { return .zero }
        let delta = CGPoint(x: point.x - bounds.midX, y: point.y - bounds.midY)
        let travel = max(1, min(bounds.width, bounds.height) * 0.35)
        let radius = max(hypot(delta.x, delta.y), travel)
        return GameAnalogAxes(normalizedX: Double(delta.x / radius), normalizedY: Double(delta.y / radius))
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
        return Self.directionMask(x: (point.x - bounds.midX) / distance, y: (point.y - bounds.midY) / distance,
                                  threshold: 0.3827)
    }

    static func digitalStickMask(_ axes: GameAnalogAxes) -> UInt16 {
        let x = CGFloat(axes.x) / 32767
        let y = CGFloat(axes.y) / 32767
        return hypot(x, y) > 0.25 ? directionMask(x: x, y: y, threshold: 0.3827) : 0
    }

    private static func directionMask(x: CGFloat, y: CGFloat, threshold: CGFloat) -> UInt16 {
        let length = hypot(x, y)
        guard length > 0 else { return 0 }
        var mask: UInt16 = 0
        if x / length > threshold { mask |= NativeGameButton.right.mask }
        if x / length < -threshold { mask |= NativeGameButton.left.mask }
        if y / length > threshold { mask |= NativeGameButton.down.mask }
        if y / length < -threshold { mask |= NativeGameButton.up.mask }
        return mask
    }

    private func distance(from point: CGPoint, toCenterOf bounds: CGRect) -> CGFloat {
        hypot(point.x - bounds.midX, point.y - bounds.midY)
    }
}

struct NativeTouchGameInput<ID: Hashable> {
    private enum Contact {
        case directional(UInt16)
        case button(UInt16)
        case stick(GameAnalogSide, axes: GameAnalogAxes, analog: Bool)

        var mask: UInt16 {
            switch self {
            case let .directional(mask), let .button(mask): mask
            case let .stick(_, axes, analog): analog ? 0 : NativeTouchGameHitTargets.digitalStickMask(axes)
            }
        }
    }

    private var contacts: [ID: Contact] = [:]

    var mask: UInt16 { contacts.values.reduce(0) { $0 | $1.mask } }

    var sticks: GameAnalogSticks { resolvedSticks(includeDigital: false) }

    var displayedSticks: GameAnalogSticks { resolvedSticks(includeDigital: true) }

    mutating func move(_ id: ID, to location: CGPoint, targets: NativeTouchGameHitTargets, analogEnabled: Bool = false) {
        switch contacts[id] {
        case .directional:
            contacts[id] = .directional(targets.directionMask(at: location))
        case let .stick(side, _, _):
            contacts[id] = .stick(side, axes: targets.stickAxes(for: side, at: location), analog: analogEnabled)
        case .button, nil:
            if let button = targets.button(at: location) {
                contacts[id] = .button(button.mask)
            } else if let side = targets.stick(at: location), !ownsStick(side) {
                contacts[id] = .stick(side, axes: targets.stickAxes(for: side, at: location), analog: analogEnabled)
            } else if targets.isInsideDirectionalPad(location) {
                contacts[id] = .directional(targets.directionMask(at: location))
            } else {
                contacts[id] = nil
            }
        }
    }

    mutating func end(_ id: ID) { contacts[id] = nil }

    mutating func reset() { contacts.removeAll() }

    private func ownsStick(_ side: GameAnalogSide) -> Bool {
        contacts.values.contains {
            if case let .stick(ownedSide, _, _) = $0 { return ownedSide == side }
            return false
        }
    }

    private func resolvedSticks(includeDigital: Bool) -> GameAnalogSticks {
        var result = GameAnalogSticks.zero
        for contact in contacts.values {
            if case let .stick(side, axes, analog) = contact, includeDigital || analog { result[side] = axes }
        }
        return result
    }
}
