import AVFoundation
import Foundation
import Observation

struct NativeMediaTrack: Equatable, Identifiable {
    let id = UUID()
    let title: String
    let languageTag: String?
    let episodeIdentity: PlaybackEpisodeTrackIdentity?
}

@MainActor
@Observable
final class NativeMediaTracks {
    private struct Group {
        let selection: AVMediaSelectionGroup
        let options: [AVMediaSelectionOption]
        let tracks: [NativeMediaTrack]

        init(_ selection: AVMediaSelectionGroup, kind: AVMediaCharacteristic) async {
            self.selection = selection
            let options = selection.options.filter(\.isPlayable)
            self.options = options
            let names = options.map(\.displayName)
            let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
            var tracks: [NativeMediaTrack] = []
            for (index, option) in options.enumerated() {
                let name = names[index]
                let title = counts[name, default: 0] > 1 ? "\(name) (\(index + 1))" : name
                let language = option.extendedLanguageTag ?? option.locale?.identifier
                let metadataTitle = try? await option.commonMetadata.first { $0.commonKey == .commonKeyTitle }?.load(.stringValue)
                let matchingTitle = metadataTitle ?? name
                let isForced = kind == .legible && (option.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
                    || PlaybackEpisodeTrackIdentity.namesForcedSubtitles(matchingTitle))
                tracks.append(NativeMediaTrack(title: title, languageTag: language, episodeIdentity:
                    PlaybackEpisodeTrackIdentity(language: language, title: matchingTitle, isForced: isForced)))
            }
            self.tracks = tracks
        }

        static func load(from asset: AVAsset, kind: AVMediaCharacteristic) async -> Group? {
            guard let selection = try? await asset.loadMediaSelectionGroup(for: kind) else { return nil }
            return await Group(selection, kind: kind)
        }

        func option(for id: NativeMediaTrack.ID) -> AVMediaSelectionOption? {
            tracks.firstIndex(where: { $0.id == id }).map { options[$0] }
        }

        func selectedID(in item: AVPlayerItem) -> NativeMediaTrack.ID? {
            guard let option = item.currentMediaSelection.selectedMediaOption(in: selection),
                  let index = options.firstIndex(of: option) else { return nil }
            return tracks[index].id
        }
    }

    private var audio: Group?
    private var embeddedSubtitles: Group?
    @ObservationIgnored private weak var item: AVPlayerItem?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    private(set) var hasLoadedTracks = false
    private(set) var selectedAudioTrack: NativeMediaTrack.ID?
    private(set) var selectedEmbeddedSubtitle: NativeMediaTrack.ID?

    var audioTracks: [NativeMediaTrack] { audio?.tracks ?? [] }
    var embeddedSubtitleTracks: [NativeMediaTrack] { embeddedSubtitles?.tracks ?? [] }
    var canTurnSubtitlesOff: Bool { embeddedSubtitles?.selection.allowsEmptySelection ?? true }

    struct EpisodeTrackMatch {
        let group: AVMediaSelectionGroup
        let option: AVMediaSelectionOption
        let identity: PlaybackEpisodeTrackIdentity
    }

    static func matchingEpisodeTrack(_ identity: PlaybackEpisodeTrackIdentity, kind: AVMediaCharacteristic,
                                     in asset: AVAsset, requiresUniqueLanguage: Bool = false) async -> EpisodeTrackMatch? {
        guard let group = await Group.load(from: asset, kind: kind) else { return nil }
        let candidates = group.tracks.compactMap { track in track.episodeIdentity.map { (id: track.id, track: $0) } }
        if requiresUniqueLanguage, candidates.filter({ candidate in
            candidate.track.language == identity.language
                && (kind != .legible || candidate.track.isForced == identity.isForced)
        }).count != 1 { return nil }
        guard let id = identity.match(in: candidates), let option = group.option(for: id),
              let match = candidates.first(where: { $0.id == id })?.track else { return nil }
        return EpisodeTrackMatch(group: group.selection, option: option, identity: match)
    }

    func load(for item: AVPlayerItem, onLoaded: @escaping () -> Void) {
        reset()
        self.item = item
        loadTask = Task { [weak self] in
            let asset = item.asset
            async let audio = Group.load(from: asset, kind: .audible)
            async let subtitles = Group.load(from: asset, kind: .legible)
            let (audioGroup, subtitleGroup) = await (audio, subtitles)
            guard let self, self.item === item, !Task.isCancelled else { return }
            self.audio = audioGroup
            embeddedSubtitles = subtitleGroup
            hasLoadedTracks = true
            synchronizeSelection(for: item)
            onLoaded()
        }
    }

    func reset() {
        loadTask?.cancel()
        loadTask = nil
        item = nil
        audio = nil
        embeddedSubtitles = nil
        hasLoadedTracks = false
        selectedAudioTrack = nil
        selectedEmbeddedSubtitle = nil
    }

    func synchronizeSelection(for item: AVPlayerItem) {
        guard self.item === item else { return }
        selectedAudioTrack = audio?.selectedID(in: item)
        selectedEmbeddedSubtitle = embeddedSubtitles?.selectedID(in: item)
    }

    func keepEmbeddedSubtitlesOff(for item: AVPlayerItem) {
        guard self.item === item, let group = embeddedSubtitles?.selection, group.allowsEmptySelection else { return }
        if item.currentMediaSelection.selectedMediaOption(in: group) != nil {
            item.select(nil, in: group)
        }
        synchronizeSelection(for: item)
    }

    func selectAudioTrack(_ id: NativeMediaTrack.ID) {
        guard let item, let audio, let option = audio.option(for: id) else { return }
        item.select(option, in: audio.selection)
        synchronizeSelection(for: item)
    }

    #if os(iOS)
    func selectedSeriesAudioIdentity(_ id: NativeMediaTrack.ID, for item: AVPlayerItem) -> PlaybackEpisodeTrackIdentity? {
        guard let audio, let option = audio.option(for: id) else { return nil }
        return selectedSeriesAudioIdentity(option, in: audio.selection, for: item)
    }
    #endif

    #if os(tvOS) || os(iOS)
    func selectedSeriesAudioIdentity(_ option: AVMediaSelectionOption?, in group: AVMediaSelectionGroup,
                                     for item: AVPlayerItem) -> PlaybackEpisodeTrackIdentity? {
        guard self.item === item, let audio, audio.selection == group, let option,
              let index = audio.options.firstIndex(of: option),
              item.currentMediaSelection.selectedMediaOption(in: group) == option,
              let identity = audio.tracks[index].episodeIdentity else { return nil }
        let choices = audio.tracks.compactMap { track in track.episodeIdentity.map { (track.id, $0) } }
        return identity.match(in: choices) == audio.tracks[index].id ? identity : nil
    }

    #endif

    #if os(tvOS)
    func primarySeriesSubtitleAction(_ option: AVMediaSelectionOption?, in group: AVMediaSelectionGroup,
                                     for item: AVPlayerItem) -> PrimarySeriesSubtitleAction? {
        guard self.item === item, let embeddedSubtitles, embeddedSubtitles.selection == group else { return nil }
        guard let option else { return .off }
        return embeddedSubtitles.options.firstIndex(of: option).map { .embedded(embeddedSubtitles.tracks[$0].id) }
    }
    #endif

    func canSelectEmbeddedSubtitle(_ id: NativeMediaTrack.ID?) -> Bool {
        guard let id else { return canTurnSubtitlesOff }
        return embeddedSubtitles?.option(for: id) != nil
    }

    func selectEmbeddedSubtitle(_ id: NativeMediaTrack.ID?) {
        guard let item, let embeddedSubtitles else { return }
        item.select(id.flatMap(embeddedSubtitles.option), in: embeddedSubtitles.selection)
        synchronizeSelection(for: item)
    }
}
