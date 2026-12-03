#if os(iOS)
import AVKit
import Foundation

enum PlaybackVideoFit: String, CaseIterable, Identifiable {
    case fit
    case zoomToFill = "autoCrop"
    case stretch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fit: String(localized: "Fit")
        case .zoomToFill: String(localized: "Zoom to Fill")
        case .stretch: String(localized: "Stretch")
        }
    }

    var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: .resizeAspect
        case .zoomToFill: .resizeAspectFill
        case .stretch: .resize
        }
    }

    static func isAvailable(isAudio: Bool, isLive: Bool, synchronized: Bool) -> Bool {
        !isAudio && !isLive && !synchronized
    }
}

struct PlaybackVideoFitPreferences {
    static let storageKey = "playback.videoFitByAccount"

    private var modes: [String: String]

    init(data: Data = Data()) {
        modes = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    func mode(for accountID: String) -> PlaybackVideoFit {
        modes[accountID].flatMap(PlaybackVideoFit.init(rawValue:)) ?? .fit
    }

    mutating func set(_ mode: PlaybackVideoFit, for accountID: String) {
        modes[accountID] = mode == .fit ? nil : mode.rawValue
    }

    var data: Data { (try? JSONEncoder().encode(modes)) ?? Data() }
}
#endif
