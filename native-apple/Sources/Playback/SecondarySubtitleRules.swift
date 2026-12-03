import Foundation

enum SecondarySubtitleRules {
    static func availableTracks(_ tracks: [PlaybackSubtitleTrack], primary: Int?) -> [PlaybackSubtitleTrack] {
        tracks.filter { $0.supportsSecondary && $0.id != primary }
    }

    static func delay(_ value: Double) -> Double {
        value.isFinite ? min(5, max(-5, value)) : 0
    }

    static func cueTime(mediaTime: Double, delay: Double) -> Double {
        mediaTime - Self.delay(delay)
    }
}

struct SecondarySubtitleAppearance: Codable, Equatable {
    static let storageKey = "nativeSecondarySubtitleAppearance"

    var foreground: CaptionAppearance.Foreground?
    var textSize: Double?
    var separation: Double = 0

    init() {}

    init(data: Data) {
        self = (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }
    var renderedSeparation: Double { separation.isFinite ? min(0.06, max(0, separation)) : 0 }

    func spacing(forHeight height: Double) -> Double {
        8 + max(0, height) * renderedSeparation
    }

    func style(basedOn primary: CaptionAppearance) -> CaptionAppearance {
        var style = primary
        if let foreground { style.foreground = foreground }
        if let textSize, textSize.isFinite { style.textSize = textSize }
        return style
    }
}
