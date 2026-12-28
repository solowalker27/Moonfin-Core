#if os(iOS) || os(tvOS)
import AVKit
import Foundation

enum PlaybackVideoFit: String, CaseIterable, Identifiable {
    case fit
    case zoomToFill = "autoCrop"
    case stretch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fit: String(localized: LocalizedStringResource("Fit"))
        case .zoomToFill: String(localized: LocalizedStringResource("Zoom to Fill"))
        case .stretch: String(localized: LocalizedStringResource("Stretch"))
        }
    }

    #if os(tvOS)
    var symbol: String {
        switch self {
        case .fit: "arrow.down.right.and.arrow.up.left"
        case .zoomToFill: "arrow.up.left.and.arrow.down.right"
        case .stretch: "arrow.left.and.right"
        }
    }
    #endif

    var next: Self {
        switch self {
        case .fit: .zoomToFill
        case .zoomToFill: .stretch
        case .stretch: .fit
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
