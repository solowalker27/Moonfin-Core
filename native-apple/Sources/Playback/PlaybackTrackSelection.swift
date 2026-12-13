import Foundation

enum PlaybackSubtitleChoice: Hashable, Sendable {
    case automatic, off, track(Int)

    var serverIndex: Int? {
        switch self {
        case .automatic: nil
        case .off: -1
        case .track(let index): index >= 0 ? index : nil
        }
    }

    var needsEncoding: Bool { (serverIndex ?? -1) >= 0 }
}

struct PlaybackTrackSelection: Hashable, Sendable {
    private(set) var sourceID: String?
    var plexPartID: Int?
    var plexAudioChoice: PlexPreplayAudio.Choice?
    var plexMultipartFiles: [PlexPreplayFile] = []
    var plexEmbeddedSubtitle: PlexPreplayCaptions.Choice?
    var plexSidecarSubtitle: PlexPreplayCaptions.Choice?
    var audioIndex: Int?
    var subtitles = PlaybackSubtitleChoice.automatic

    var isExplicit: Bool { (audioIndex ?? -1) >= 0 || subtitles.serverIndex != nil }

    mutating func changeSource(to id: String?) {
        let next = id?.isEmpty == false ? id : nil
        guard sourceID != next else { return }
        sourceID = next
        plexPartID = nil
        plexAudioChoice = nil
        plexMultipartFiles = []
        plexEmbeddedSubtitle = nil
        plexSidecarSubtitle = nil
        audioIndex = nil
        subtitles = .automatic
    }

    func validated(for id: String?, audio: [Int], subtitles subtitleIndices: [Int]) -> Self? {
        guard let id, sourceID == id else { return nil }
        var selection = self
        if let audioIndex, audioIndex < 0 || !audio.contains(audioIndex) {
            selection.audioIndex = nil
            selection.plexAudioChoice = nil
        }
        if case .track(let index) = subtitles, index < 0 || !subtitleIndices.contains(index) {
            selection.subtitles = .automatic
        }
        if selection.plexEmbeddedSubtitle?.id != selection.subtitles.serverIndex { selection.plexEmbeddedSubtitle = nil }
        if selection.plexSidecarSubtitle?.id != selection.subtitles.serverIndex { selection.plexSidecarSubtitle = nil }
        return selection.isExplicit ? selection : nil
    }
}
