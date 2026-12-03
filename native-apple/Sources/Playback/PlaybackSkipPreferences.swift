import SwiftUI

enum PlaybackSkipDirection: Equatable {
    case backward
    case forward
}

enum PlaybackSkipInterval: Int, CaseIterable, Identifiable {
    case one = 1
    case three = 3
    case five = 5
    case ten = 10
    case fifteen = 15
    case thirty = 30
    case fortyFive = 45
    case sixty = 60

    var id: Int { rawValue }

    var title: String {
        Duration.seconds(rawValue).formatted(.units(allowed: [.seconds], width: .wide))
    }

    func title(for direction: PlaybackSkipDirection) -> String {
        switch direction {
        case .backward: String(localized: "Back \(title)")
        case .forward: String(localized: "Forward \(title)")
        }
    }

    func symbol(for direction: PlaybackSkipDirection) -> String {
        let name = direction == .backward ? "gobackward" : "goforward"
        switch self {
        case .one, .three: return name
        default: return "\(name).\(rawValue)"
        }
    }
}

struct PlaybackSkipPreferences: DynamicProperty {
    static let backwardKey = "playback.skipBackSeconds"
    static let forwardKey = "playback.skipForwardSeconds"

    @AppStorage var backward: PlaybackSkipInterval
    @AppStorage var forward: PlaybackSkipInterval

    init(store: UserDefaults? = nil) {
        _backward = AppStorage(wrappedValue: .ten, Self.backwardKey, store: store)
        _forward = AppStorage(wrappedValue: .thirty, Self.forwardKey, store: store)
    }

    func offset(for direction: PlaybackSkipDirection) -> Double {
        switch direction {
        case .backward: -Double(backward.rawValue)
        case .forward: Double(forward.rawValue)
        }
    }
}
