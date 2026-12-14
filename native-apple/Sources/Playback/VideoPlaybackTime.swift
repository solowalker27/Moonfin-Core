import Foundation

enum VideoPlaybackTimeSlot: String, CaseIterable, Identifiable {
    case none, elapsed, totalDuration, timeRemaining, endsAt, time

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .none: LocalizedStringResource("None")
        case .elapsed: LocalizedStringResource("Time elapsed")
        case .totalDuration: MusicPlaybackTimeDisplay.totalDuration.title
        case .timeRemaining: MusicPlaybackTimeDisplay.timeRemaining.title
        case .endsAt: MusicPlaybackTimeDisplay.endsAt.title
        case .time: LocalizedStringResource("Time")
        }
    }
}

struct VideoPlaybackTimeLayout: Equatable {
    enum Position: String, CaseIterable, Identifiable {
        case aboveLeft, aboveCenter, aboveRight, belowLeft, belowCenter, belowRight

        static let above: [Self] = [.aboveLeft, .aboveCenter, .aboveRight]
        static let below: [Self] = [.belowLeft, .belowCenter, .belowRight]

        var id: Self { self }

        var title: LocalizedStringResource {
            switch self {
            case .aboveLeft, .belowLeft: "Left"
            case .aboveCenter, .belowCenter: "Center"
            case .aboveRight, .belowRight: "Right"
            }
        }

        var defaultSlot: VideoPlaybackTimeSlot {
            switch self {
            case .aboveRight: .endsAt
            case .belowLeft: .elapsed
            case .belowRight: .totalDuration
            default: .none
            }
        }
    }

    var isEnabled = false
    var plexSeekPreview = false
    var pauseWhileScrubbing = true
    var storyboard = VideoTimelineStoryboardPreferences()
    private var slots: [Position: VideoPlaybackTimeSlot] = [:]

    subscript(position: Position) -> VideoPlaybackTimeSlot {
        get { slots[position] ?? position.defaultSlot }
        set { slots[position] = newValue == position.defaultSlot ? nil : newValue }
    }
}

enum VideoTimelineStoryboardMode: String, CaseIterable, Identifiable {
    case disabled, single, strip, full

    var id: Self { self }
    var showsPreview: Bool { self != .disabled }
    var showsCompactOptions: Bool { self == .single || self == .strip }

    var title: LocalizedStringResource {
        switch self {
        case .disabled: LocalizedStringResource("Disabled")
        case .single: LocalizedStringResource("Single Thumbnail")
        case .strip: LocalizedStringResource("Filmstrip")
        case .full: LocalizedStringResource("Full Screen")
        }
    }
}

struct VideoTimelineStoryboardPreferences: Equatable {
    static let sizeRange = 10...100
    static let distanceRange = 0...100

    var sizePercent: Int
    var distancePercent: Int
    var followsPosition: Bool
    var mode: VideoTimelineStoryboardMode

    init(sizePercent: Int = 30, distancePercent: Int = 0, followsPosition: Bool = true,
         mode: VideoTimelineStoryboardMode = .single) {
        self.sizePercent = min(Self.sizeRange.upperBound, max(Self.sizeRange.lowerBound, sizePercent))
        self.distancePercent = min(Self.distanceRange.upperBound, max(Self.distanceRange.lowerBound, distancePercent))
        self.followsPosition = followsPosition
        self.mode = mode
    }
}

struct VideoTimelineStoryboardStripSlot: Identifiable {
    let index: Int
    let frame: CGRect
    let position: Double?

    var id: Int { index }
}

enum VideoTimelineStoryboardGeometry {
    static let stripOverflow: CGFloat = 16
    static let maxStripNeighborsPerSide = 4

    static func fullPictureFrame(in bounds: CGRect, pictureSize: CGSize) -> CGRect? {
        guard bounds.minX.isFinite, bounds.minY.isFinite, bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0, pictureSize.width.isFinite, pictureSize.height.isFinite,
              pictureSize.width > 0, pictureSize.height > 0 else { return nil }
        let scale = min(bounds.width / pictureSize.width, bounds.height / pictureSize.height)
        let width = pictureSize.width * scale
        let height = pictureSize.height * scale
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    static func frame(trackWidth: CGFloat, availableHeight: CGFloat, imageAspect: CGFloat,
                      seekFraction: Double, preferences: VideoTimelineStoryboardPreferences) -> CGRect? {
        guard trackWidth.isFinite, trackWidth > 0, availableHeight.isFinite, availableHeight > 0,
              imageAspect.isFinite, imageAspect > 0, seekFraction.isFinite else { return nil }

        let size = CGFloat(min(100, max(10, preferences.sizePercent)))
        let scale = 0.5 + (size - 10) / 90 * 1.5
        let heightBudget = min(availableHeight, trackWidth * imageAspect)
        let height = min(heightBudget, max(24, heightBudget * scale / 2))
        let width = min(trackWidth, height / imageAspect)
        guard width > 0, height > 0 else { return nil }

        let fraction = CGFloat(min(1, max(0, seekFraction)))
        let thumbRadius = min(7, trackWidth / 2)
        let thumb = thumbRadius + fraction * (trackWidth - 2 * thumbRadius)
        let left = preferences.followsPosition ? min(trackWidth - width, max(0, thumb - width / 2)) : (trackWidth - width) / 2
        let travel = min(trackWidth, availableHeight - height)
        let distance = CGFloat(min(100, max(0, preferences.distancePercent))) / 100
        return CGRect(x: left, y: distance * travel, width: width, height: height)
    }

    static func stripSlots(center: CGRect, trackWidth: CGFloat, position: Double, duration: Double,
                           skipInterval: Double, reversed: Bool) -> [VideoTimelineStoryboardStripSlot] {
        guard trackWidth.isFinite, trackWidth > 0, center.width.isFinite, center.width > 0,
              center.minX.isFinite, position.isFinite, duration.isFinite, duration >= 0,
              skipInterval.isFinite, skipInterval > 0 else { return [] }
        let step = center.width + 4
        func count(available: CGFloat) -> Int {
            Int(min(CGFloat(maxStripNeighborsPerSide), max(0, (available / step).rounded(.down) + 1)))
        }
        let left = count(available: center.minX + stripOverflow)
        let right = count(available: trackWidth + stripOverflow - center.maxX)
        return (-left...right).compactMap { offset in
            let frame = center.offsetBy(dx: CGFloat(offset) * step, dy: 0)
            guard frame.maxX > -stripOverflow, frame.minX < trackWidth + stripOverflow else { return nil }
            let index = reversed ? -offset : offset
            let seconds = ((position + Double(index) * skipInterval) * 1_000).rounded() / 1_000
            let sample = seconds.isFinite && (0...duration).contains(seconds) ? seconds : nil
            return VideoTimelineStoryboardStripSlot(index: index, frame: frame, position: sample)
        }
    }
}

struct VideoPlaybackTimePreferences {
    static let storageKey = "videoPlaybackTimeLayoutByProfile"
    private var fields: [String: [String: String]]

    init(data: Data) {
        fields = (try? JSONDecoder().decode([String: [String: String]].self, from: data)) ?? [:]
    }

    func layout(for accountID: String?) -> VideoPlaybackTimeLayout {
        var layout = VideoPlaybackTimeLayout()
        guard let accountID, let saved = fields[accountID] else { return layout }
        layout.isEnabled = saved["enabled"] == "true"
        layout.plexSeekPreview = saved["plexSeekPreview"] == "true"
        layout.pauseWhileScrubbing = saved["pauseWhileScrubbing"] != "false"
        layout.storyboard = VideoTimelineStoryboardPreferences(
            sizePercent: saved["storyboardSizePercent"].flatMap(Int.init) ?? layout.storyboard.sizePercent,
            distancePercent: saved["storyboardDistancePercent"].flatMap(Int.init) ?? layout.storyboard.distancePercent,
            followsPosition: saved["storyboardFollowsPosition"] != "false",
            mode: saved["storyboardMode"].flatMap(VideoTimelineStoryboardMode.init) ?? .single
        )
        for position in VideoPlaybackTimeLayout.Position.allCases {
            if let value = saved[position.rawValue].flatMap(VideoPlaybackTimeSlot.init) {
                layout[position] = value
            }
        }
        return layout
    }

    mutating func set(_ layout: VideoPlaybackTimeLayout, for accountID: String) {
        fields[accountID, default: [:]]["enabled"] = String(layout.isEnabled)
        fields[accountID, default: [:]]["plexSeekPreview"] = String(layout.plexSeekPreview)
        fields[accountID, default: [:]]["pauseWhileScrubbing"] = String(layout.pauseWhileScrubbing)
        fields[accountID, default: [:]]["storyboardSizePercent"] = String(layout.storyboard.sizePercent)
        fields[accountID, default: [:]]["storyboardDistancePercent"] = String(layout.storyboard.distancePercent)
        fields[accountID, default: [:]]["storyboardFollowsPosition"] = String(layout.storyboard.followsPosition)
        fields[accountID, default: [:]]["storyboardMode"] = layout.storyboard.mode.rawValue
        for position in VideoPlaybackTimeLayout.Position.allCases {
            fields[accountID, default: [:]][position.rawValue] = layout[position].rawValue
        }
    }

    var data: Data { (try? JSONEncoder().encode(fields)) ?? Data() }
}

struct VideoPlaybackTimeClock {
    enum Label: Equatable {
        case text(String), endsAt(String)
    }

    let position: Double
    let duration: Double?
    let rate: Double
    let now: Date
    let locale: Locale
    var timeZone: TimeZone = .current

    func label(for slot: VideoPlaybackTimeSlot) -> Label? {
        switch slot {
        case .none: return nil
        case .elapsed: return .text(MusicPlaybackTimeDisplay.duration(position))
        case .time: return .text(now.formatted(clockFormat))
        case .totalDuration:
            return trailing(.totalDuration)
        case .timeRemaining:
            return trailing(.timeRemaining)
        case .endsAt:
            return trailing(.endsAt)
        }
    }

    private var clockFormat: Date.FormatStyle {
        let uses24Hours = [.zeroToTwentyThree, .oneToTwentyFour].contains(locale.hourCycle)
        return Date.FormatStyle(locale: locale, timeZone: timeZone)
            .hour(uses24Hours ? .twoDigits(amPM: .omitted) : .defaultDigits(amPM: .abbreviated))
            .minute(.twoDigits)
    }

    private func trailing(_ display: MusicPlaybackTimeDisplay) -> Label {
        switch display.trailing(position: position, duration: duration, rate: rate, now: now,
                                locale: locale, timeZone: timeZone, clockFormat: clockFormat) {
        case .duration(let value): .text(value)
        case .remaining(let value): .text("-" + value)
        case .endsAt(let value): .endsAt(value)
        }
    }
}

struct VideoPlaybackTimelineSample {
    let position: Double
    let duration: Double
    let seekRange: ClosedRange<Double>
    let rate: Double
}
