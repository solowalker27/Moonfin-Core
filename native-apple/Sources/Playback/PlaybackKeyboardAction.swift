import SwiftUI

enum PlaybackKeyboardAction {
    case togglePlayback, close, next, previous, skipSegment, seekBack, seekForward
    case volumeUp, volumeDown, mute, subtitles, slower, faster, information

    static func action(for key: KeyEquivalent, modifiers: EventModifiers = []) -> Self? {
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return nil }
        switch String(key.character).lowercased() {
        case String(KeyEquivalent.space.character), "k": return .togglePlayback
        case String(KeyEquivalent.escape.character), "h": return .close
        case "n" where modifiers.contains(.shift): return .next
        case "p" where modifiers.contains(.shift): return .previous
        case "s": return .skipSegment
        case String(KeyEquivalent.leftArrow.character), "j": return .seekBack
        case String(KeyEquivalent.rightArrow.character), "l": return .seekForward
        case String(KeyEquivalent.upArrow.character): return .volumeUp
        case String(KeyEquivalent.downArrow.character): return .volumeDown
        case "m": return .mute
        case "c": return .subtitles
        case ",": return .slower
        case ".": return .faster
        case "i" where !modifiers.contains(.shift): return .information
        default: return nil
        }
    }

    var acceptsRepeat: Bool {
        switch self {
        case .seekBack, .seekForward, .volumeUp, .volumeDown, .slower, .faster: true
        default: false
        }
    }

    var allowedInGroup: Bool {
        switch self {
        case .close, .volumeUp, .volumeDown, .mute, .subtitles, .information: true
        default: false
        }
    }
}
