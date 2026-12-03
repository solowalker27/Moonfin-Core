enum ScreensaverContext {
    case browsing, audio, video

    static let audioPreferenceKey = "screensaver.duringAudio"

    func isEligible(allowDuringAudio: Bool, kidsMode: Bool) -> Bool {
        guard !kidsMode else { return false }
        return switch self {
        case .browsing: true
        case .audio: allowDuringAudio
        case .video: false
        }
    }
}
