import Foundation

enum PlaybackMarkerKind: String, CaseIterable, Identifiable, Sendable {
    case intro, recap, preview, commercial, credits

    static let introAndCredits: [Self] = [.intro, .credits]
    static let siloKinds: [Self] = [.intro, .recap, .preview, .credits]

    init?(serverType: String) {
        switch serverType.lowercased() {
        case "outro": self = .credits
        case "credits": return nil
        case let name: self.init(rawValue: name)
        }
    }

    var isIntroOrCredits: Bool { self == .intro || self == .credits }

    var id: String { rawValue }
    var preferenceKey: String { self == .credits ? "outro" : rawValue }

    var name: String {
        switch self {
        case .intro: String(localized: "Intro")
        case .recap: String(localized: "Recap")
        case .preview: String(localized: "Preview")
        case .commercial: String(localized: "Commercial")
        case .credits: String(localized: "Credits")
        }
    }

    var skipTitle: String {
        switch self {
        case .intro: String(localized: "Skip Intro")
        case .recap: String(localized: "Skip Recap")
        case .preview: String(localized: "Skip Preview")
        case .commercial: String(localized: "Skip Commercial")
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
    private var silentSeekMarker: PlaybackServer.Segment?

    mutating func clearSeekPromptFence() { silentSeekMarker = nil }

    mutating func decision(at position: Double, in segments: [PlaybackServer.Segment], preferences: PlaybackMarkerPreferences,
                           allowsAdditionalKinds: Bool = false, fencesPrompt: Bool = false) -> Decision {
        if let silentSeekMarker, !silentSeekMarker.range.contains(position) { clearSeekPromptFence() }
        if let previousPosition, position < previousPosition {
            consumed = consumed.filter { position > $0.range.lowerBound }
        }
        previousPosition = position
        guard let segment = segments.first(where: {
            $0.range.contains(position) && $0.kind.map { allowsAdditionalKinds || $0.isIntroOrCredits } == true
        }), !consumed.contains(segment), let kind = segment.kind else { return .none }
        let action = preferences[kind]
        guard let minimum = action.minimumDuration,
              segment.endTicks - segment.startTicks >= Int64(minimum * 10_000_000) else { return .none }
        if action == .prompt {
            if fencesPrompt { silentSeekMarker = segment }
            return silentSeekMarker == segment ? .none : .prompt(segment)
        }
        consumed.insert(segment)
        return .automatic(segment)
    }
}

enum PlaybackMarkerCountdownStyle: String, CaseIterable, Identifiable {
    case progressBar, timer, both, none

    static let storageKey = "playback.mediaSegmentCountdown"
    static let defaultValue = Self.both
    var id: String { rawValue }
    var showsProgress: Bool { self == .progressBar || self == .both }
    var showsTimer: Bool { self == .timer || self == .both }

    static func timerText(seconds remainingSeconds: Int) -> String {
        let seconds = (remainingSeconds % 60).formatted(.number.precision(.integerLength(2)))
        let minutes = (remainingSeconds / 60).formatted(.number.grouping(.never))
        let time = remainingSeconds >= 60 ? "\(minutes):\(seconds)" : ":\(seconds)"
        return String(localized: "Ends in \(time)")
    }

    var title: LocalizedStringResource {
        switch self {
        case .progressBar: LocalizedStringResource("Progress Bar")
        case .timer: LocalizedStringResource("Timer")
        case .both: LocalizedStringResource("Both")
        case .none: LocalizedStringResource("None")
        }
    }
}

struct PlaybackMarkerCountdown {
    let style: PlaybackMarkerCountdownStyle
    let remainingSeconds: Int
    let remainingFraction: Double

    init?(style: PlaybackMarkerCountdownStyle, range: Range<Double>, position: Double) {
        let duration = range.upperBound - range.lowerBound
        guard style != .none, duration.isFinite, duration > 0, position.isFinite else { return nil }
        let remaining = min(duration, max(0, range.upperBound - position))
        guard let remainingSeconds = Int(exactly: remaining.rounded(.down)) else { return nil }
        self.style = style
        self.remainingSeconds = remainingSeconds
        remainingFraction = remaining / duration
    }

    var showsProgress: Bool { style.showsProgress }
    var showsRingNumber: Bool { style == .both && remainingSeconds < 60 }
    var showsInlineTimer: Bool { style.showsTimer && !showsRingNumber }
    var timerText: String { PlaybackMarkerCountdownStyle.timerText(seconds: remainingSeconds) }

    var accessibilityValue: String {
        showsInlineTimer || showsRingNumber ? timerText : remainingFraction.formatted(.percent.precision(.fractionLength(0)))
    }
}

enum PlaybackMarkerAutoHide: String, CaseIterable, Identifiable {
    case fiveSeconds = "s5"
    case tenSeconds = "s10"
    case off

    static let storageKey = "playback.mediaSegmentAutoHide"
    static let defaultValue = Self.off
    var id: String { rawValue }

    private var seconds: Int? {
        switch self {
        case .fiveSeconds: 5
        case .tenSeconds: 10
        case .off: nil
        }
    }

    var duration: Duration? { seconds.map { .seconds($0) } }

    var title: LocalizedStringResource {
        guard let seconds else { return LocalizedStringResource("Off") }
        return LocalizedStringResource("\(seconds.formatted())s")
    }
}
