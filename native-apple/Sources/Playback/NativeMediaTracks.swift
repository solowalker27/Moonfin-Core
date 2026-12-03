import AVFoundation
import Foundation
import Observation

struct NativeMediaTrack: Equatable, Identifiable {
    let id = UUID()
    let title: String
    let languageTag: String?
}

@MainActor
@Observable
final class NativeMediaTracks {
    private struct Group {
        let selection: AVMediaSelectionGroup
        let options: [AVMediaSelectionOption]
        let tracks: [NativeMediaTrack]

        init(_ selection: AVMediaSelectionGroup) {
            self.selection = selection
            let options = selection.options.filter(\.isPlayable)
            self.options = options
            let names = options.map(\.displayName)
            let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
            tracks = options.enumerated().map { index, option in
                let name = names[index]
                let title = counts[name, default: 0] > 1 ? "\(name) (\(index + 1))" : name
                return NativeMediaTrack(title: title, languageTag: option.extendedLanguageTag ?? option.locale?.identifier)
            }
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
    private(set) var selectedAudioTrack: NativeMediaTrack.ID?
    private(set) var selectedEmbeddedSubtitle: NativeMediaTrack.ID?

    var audioTracks: [NativeMediaTrack] { audio?.tracks ?? [] }
    var embeddedSubtitleTracks: [NativeMediaTrack] { embeddedSubtitles?.tracks ?? [] }
    var canTurnSubtitlesOff: Bool { embeddedSubtitles?.selection.allowsEmptySelection ?? true }

    func load(for item: AVPlayerItem) {
        reset()
        self.item = item
        loadTask = Task { [weak self] in
            let asset = item.asset
            async let audio = try? asset.loadMediaSelectionGroup(for: .audible)
            async let subtitles = try? asset.loadMediaSelectionGroup(for: .legible)
            let (audioGroup, subtitleGroup) = await (audio, subtitles)
            guard let self, self.item === item, !Task.isCancelled else { return }
            self.audio = audioGroup.map(Group.init)
            embeddedSubtitles = subtitleGroup.map(Group.init)
            synchronizeSelection(for: item)
        }
    }

    func reset() {
        loadTask?.cancel()
        loadTask = nil
        item = nil
        audio = nil
        embeddedSubtitles = nil
        selectedAudioTrack = nil
        selectedEmbeddedSubtitle = nil
    }

    func synchronizeSelection(for item: AVPlayerItem) {
        guard self.item === item else { return }
        selectedAudioTrack = audio?.selectedID(in: item)
        selectedEmbeddedSubtitle = embeddedSubtitles?.selectedID(in: item)
    }

    func selectAudioTrack(_ id: NativeMediaTrack.ID) {
        guard let item, let audio, let option = audio.option(for: id) else { return }
        item.select(option, in: audio.selection)
        synchronizeSelection(for: item)
    }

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
