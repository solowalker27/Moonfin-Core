import Foundation

enum ScreensaverDelay: Int, CaseIterable, Identifiable {
    case one = 1, two = 2, three = 3, five = 5, ten = 10, fifteen = 15, thirty = 30
    var id: Self { self }
    var seconds: TimeInterval { TimeInterval(rawValue * 60) }
}

enum ScreensaverBackdrop: String, CaseIterable, Identifiable {
    case library = "Library Art"
    case black = "Black"
    case moonfin = "Moonfin"
    case calm = "Calm"
    case neonPulse = "Neon Pulse"
    case aurora = "Aurora"

    var id: Self { self }
}

enum ScreensaverComponent: String, CaseIterable, Identifiable {
    case logo = "Moonfin Logo"
    case clock = "Clock"
    case runner = "Runner"
    case none = "None"

    var id: Self { self }
}

enum ScreensaverMovement: String, CaseIterable, Identifiable {
    case stationary = "Stationary"
    case slow = "Slow"
    case moderate = "Moderate"
    case fast = "Fast"
    case ultra = "Ultra"

    var id: Self { self }

    var speed: Double {
        switch self {
        case .stationary: 0
        case .slow: 0.45
        case .moderate: 0.70
        case .fast: 1
        case .ultra: 1.60
        }
    }

    func runnerStride(at elapsed: TimeInterval, reduceMotion: Bool) -> Double {
        guard !reduceMotion, elapsed.isFinite, elapsed > 0 else { return 0 }
        let pace = self == .stationary ? 1 : speed
        return (elapsed * pace / 0.62).truncatingRemainder(dividingBy: 1)
    }
}

enum ScreensaverSize: String, CaseIterable, Identifiable {
    case thumbnail = "Thumbnail"
    case small = "Small"
    case medium = "Medium"
    case large = "Large"

    var id: Self { self }

    var proportion: Double {
        switch self {
        case .thumbnail: 0.14
        case .small: 0.22
        case .medium: 0.32
        case .large: 0.44
        }
    }
}

enum ScreensaverPosition: String, CaseIterable, Identifiable {
    case topLeft = "Top Left", topCenter = "Top Center", topRight = "Top Right"
    case middleLeft = "Middle Left", middle = "Center", middleRight = "Middle Right"
    case bottomLeft = "Bottom Left", bottomCenter = "Bottom Center", bottomRight = "Bottom Right"

    var id: Self { self }

    var horizontal: Double {
        switch self {
        case .topLeft, .middleLeft, .bottomLeft: 0
        case .topRight, .middleRight, .bottomRight: 1
        default: 0.5
        }
    }

    var vertical: Double {
        switch self {
        case .topLeft, .topCenter, .topRight: 0
        case .bottomLeft, .bottomCenter, .bottomRight: 1
        default: 0.5
        }
    }
}

enum ScreensaverArtwork: String, CaseIterable, Identifiable, Sendable {
    case moviesAndShows = "Movies and Shows"
    case movies = "Movies"
    case shows = "Shows"

    var id: Self { self }

    func includes(_ item: MediaItem) -> Bool {
        switch self {
        case .moviesAndShows: item.type == "Movie" || item.type == "Series"
        case .movies: item.type == "Movie"
        case .shows: item.type == "Series"
        }
    }
}

struct ScreensaverConfiguration {
    #if os(tvOS)
    var enabled = true
    #else
    var enabled = false
    #endif
    var delay = ScreensaverDelay.five
    var backdrop = ScreensaverBackdrop.library
    var component = ScreensaverComponent.logo
    var movement = ScreensaverMovement.moderate
    var size = ScreensaverSize.medium
    var position = ScreensaverPosition.bottomRight
    var artwork = ScreensaverArtwork.moviesAndShows
    var dimming = 30
}

struct ScreensaverIdleState {
    private(set) var deadline: TimeInterval?
    private(set) var isShowing = false
    private var enabled = false
    private var eligible = false
    private var delay: TimeInterval = 0

    mutating func configure(enabled: Bool, eligible: Bool, delay: TimeInterval, at now: TimeInterval) {
        self.enabled = enabled
        self.eligible = eligible
        self.delay = delay
        if !enabled || !eligible { isShowing = false }
        rearm(at: now)
    }

    mutating func activity(at now: TimeInterval) {
        guard !isShowing else { return }
        rearm(at: now)
    }

    mutating func advance(to now: TimeInterval) {
        guard let deadline, now >= deadline, eligible, enabled else { return }
        self.deadline = nil
        isShowing = true
    }

    @discardableResult
    mutating func preview() -> Bool {
        guard eligible else { return false }
        deadline = nil
        isShowing = true
        return true
    }

    @discardableResult
    mutating func dismiss(at now: TimeInterval) -> Bool {
        guard isShowing else { return false }
        isShowing = false
        rearm(at: now)
        return true
    }

    private mutating func rearm(at now: TimeInterval) {
        deadline = eligible && enabled && !isShowing && delay > 0 ? now + delay : nil
    }
}

enum ScreensaverMotion {
    static func reflectedPosition(_ distance: Double, extent: Double) -> Double {
        reflectedTravel(distance, extent: extent).position
    }

    static func reflectedTravel(_ distance: Double, extent: Double) -> (position: Double, towardStart: Bool) {
        let period = extent * 2
        guard extent > 0, period.isFinite, distance.isFinite else { return (0, false) }
        let remainder = distance.truncatingRemainder(dividingBy: period)
        let offset = remainder < 0 ? remainder + period : remainder
        return offset < extent ? (offset, false) : (period - offset, true)
    }
}
