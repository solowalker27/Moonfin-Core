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
    enum EmbeddedJellyfinPGS: Hashable, Sendable {
        case off
        case track(PlaybackInformation.Track)
        case episode(PlaybackInformation.Track?)
    }

    private(set) var sourceID: String?
    var plexPartID: Int?
    var plexAudioChoice: PlexPreplayAudio.Choice?
    var plexMultipartFiles: [PlexPreplayFile] = []
    var plexEmbeddedSubtitle: PlexPreplayCaptions.Choice?
    var plexSidecarSubtitle: PlexPreplayCaptions.Choice?
    var audioIndex: Int?
    var subtitles = PlaybackSubtitleChoice.automatic
    var prefersNativeJellyfinSeriesSubtitle = false
    var prefersNativeJellyfinExternalPGS = false
    var prefersNativeJellyfinMovieSubtitleOff = false
    var embeddedJellyfinPGS: EmbeddedJellyfinPGS?
    var jellyfinExternalSubRip: PlaybackSubtitleTrack?

    var isExplicit: Bool { (audioIndex ?? -1) >= 0 || subtitles.serverIndex != nil }
    var nativeJellyfinMovieSubRip: PlaybackSubtitleTrack? {
        guard let track = jellyfinExternalSubRip, track.isJellyfinExternalSubRip,
              subtitles == .track(track.id), audioIndex == nil else { return nil }
        return track
    }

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
        prefersNativeJellyfinSeriesSubtitle = false
        prefersNativeJellyfinExternalPGS = false
        prefersNativeJellyfinMovieSubtitleOff = false
        embeddedJellyfinPGS = nil
        jellyfinExternalSubRip = nil
    }

    mutating func refreshAudioIndex(for id: String, before: [PlaybackInformation.Track], after: [PlaybackInformation.Track]) {
        guard sourceID == id, let audioIndex else { return }
        guard let previous = before.first(where: { $0.kind == .audio && $0.id == audioIndex }) else {
            self.audioIndex = nil
            return
        }
        func matches(_ track: PlaybackInformation.Track) -> Bool {
            track.kind == .audio && track.codec == previous.codec && track.language == previous.language
                && track.title == previous.title && track.displayTitle == previous.displayTitle
                && track.profile == previous.profile && track.channels == previous.channels
                && track.channelLayout == previous.channelLayout
        }
        // A server can prepend an external subtitle and renumber embedded tracks.
        let refreshed = after.filter(matches)
        self.audioIndex = before.filter(matches).count == 1 && refreshed.count == 1 ? refreshed.first?.id : nil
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
            selection.prefersNativeJellyfinSeriesSubtitle = false
            selection.prefersNativeJellyfinExternalPGS = false
            selection.embeddedJellyfinPGS = nil
        }
        if selection.plexEmbeddedSubtitle?.id != selection.subtitles.serverIndex { selection.plexEmbeddedSubtitle = nil }
        if selection.plexSidecarSubtitle?.id != selection.subtitles.serverIndex { selection.plexSidecarSubtitle = nil }
        return selection.isExplicit ? selection : nil
    }
}
