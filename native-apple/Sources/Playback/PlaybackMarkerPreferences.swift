import Foundation

enum PlaybackMarkerKind: String, CaseIterable, Identifiable, Sendable {
    case intro, recap, preview, credits

    var id: String { rawValue }
    var preferenceKey: String { self == .credits ? "outro" : rawValue }

    var name: String {
        switch self {
        case .intro: String(localized: "Intro")
        case .recap: String(localized: "Recap")
        case .preview: String(localized: "Preview")
        case .credits: String(localized: "Credits")
        }
    }

    var skipTitle: String {
        switch self {
        case .intro: String(localized: "Skip Intro")
        case .recap: String(localized: "Skip Recap")
        case .preview: String(localized: "Skip Preview")
        case .credits: String(localized: "Skip Credits")
        }
    }
}

enum PlaybackMarkerAction: String, CaseIterable, Identifiable {
    case disabled = "doNothing"
    case prompt = "askToSkip"
    case automatic = "skip"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .disabled: String(localized: "Do Nothing")
        case .prompt: String(localized: "Ask to Skip")
        case .automatic: String(localized: "Skip Automatically")
        }
    }

    var minimumDuration: Double? {
        switch self {
        case .disabled: nil
        case .prompt: 3
        case .automatic: 1
        }
    }
}

struct PlaybackMarkerPreferences {
    // Keep the original key so existing Silo choices apply to the shared playback settings.
    static let storageKey = "siloMediaSegmentActions"
    static let defaultValue = "intro:askToSkip,outro:askToSkip"
    private var actions: [PlaybackMarkerKind: PlaybackMarkerAction] = [:]

    init(raw: String) {
        for entry in raw.split(separator: ",") {
            let pair = entry.split(separator: ":", omittingEmptySubsequences: false)
            guard pair.count == 2,
                  let kind = PlaybackMarkerKind.allCases.first(where: { $0.preferenceKey == pair[0].trimmingCharacters(in: .whitespaces) })
            else { continue }
            actions[kind] = PlaybackMarkerAction(rawValue: pair[1].trimmingCharacters(in: .whitespaces)) ?? .disabled
        }
    }

    var needsMarkers: Bool { actions.values.contains(where: { $0 != .disabled }) }

    subscript(kind: PlaybackMarkerKind) -> PlaybackMarkerAction {
        get { actions[kind] ?? .disabled }
        set { actions[kind] = newValue }
    }

    var rawValue: String {
        PlaybackMarkerKind.allCases.compactMap { kind in
            actions[kind].map { "\(kind.preferenceKey):\($0.rawValue)" }
        }.joined(separator: ",")
    }
}

struct PlaybackMarkerState {
    enum Decision {
        case none
        case prompt(PlaybackServer.Segment)
        case automatic(PlaybackServer.Segment)
    }

    private var consumed = Set<PlaybackServer.Segment>()
    private var previousPosition: Double?

    mutating func decision(at position: Double, in segments: [PlaybackServer.Segment],
                           preferences: PlaybackMarkerPreferences) -> Decision {
        if let previousPosition, position < previousPosition {
            consumed = consumed.filter { position > $0.range.lowerBound }
        }
        previousPosition = position
        guard let segment = segments.first(where: { $0.range.contains(position) }),
              !consumed.contains(segment) else { return .none }
        let kind: PlaybackMarkerKind
        switch segment.type.lowercased() {
        case "intro": kind = .intro
        case "outro": kind = .credits
        default: return .none
        }
        let action = preferences[kind]
        guard let minimum = action.minimumDuration,
              segment.endTicks - segment.startTicks >= Int64(minimum * 10_000_000) else { return .none }
        if action == .prompt { return .prompt(segment) }
        consumed.insert(segment)
        return .automatic(segment)
    }
}
