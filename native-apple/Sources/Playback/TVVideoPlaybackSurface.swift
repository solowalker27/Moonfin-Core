#if os(tvOS)
import AVKit
import SwiftUI

enum TVPlayerButtons: String {
    static let hiddenStorageKey = "hiddenOsdButtonsTv"

    case speed
    case info
    case zoom
    case quality
    case favorite
    case audio

    func isShown(in stored: String) -> Bool {
        !stored.split(separator: ",").contains(Substring(rawValue))
    }

    func settingShown(_ show: Bool, in stored: String) -> String {
        var hidden = stored.split(separator: ",").map(String.init)
        if show {
            hidden.removeAll { $0 == rawValue }
        } else if !hidden.contains(rawValue) {
            hidden.append(rawValue)
        }
        return hidden.joined(separator: ",")
    }
}

enum TVClickpadSeekMode: String, CaseIterable {
    static let storageKey = "appleTvClickpadSeekMode"

    case always
    case controlsVisible
    case pausedOnly

    var title: LocalizedStringKey {
        switch self {
        case .always: LocalizedStringKey("Always")
        case .controlsVisible: LocalizedStringKey("When controls are showing")
        case .pausedOnly: LocalizedStringKey("Only while paused")
        }
    }
}


struct TVPlaybackChapter: Equatable {
    let title: String
    let sourceTime: Double
}

struct TVPlaybackChapterPreview: Equatable, Identifiable {
    let chapter: TVPlaybackChapter
    let artwork: PlaybackChapterArtwork
    var alternateEditionID: String? = nil

    var id: Int { artwork.index }
}

// SwiftUI's VideoPlayer does not expose the Apple TV transport menu.
struct TVVideoPlaybackSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    let speeds: [PlaybackVideoSpeed]
    let selectedSpeed: PlaybackVideoSpeed
    let onSelectSpeed: (PlaybackVideoSpeed) -> Void
    var onOpenEpisodes: (() -> Void)?
    var onOpenTimeline: (() -> Void)?
    var chapters: [TVPlaybackChapter] = []
    var onSelectChapter: ((TVPlaybackChapter, AVPlayerItem) async -> Void)?
    var chapterPreviews: [TVPlaybackChapterPreview] = []
    var loadChapterPreview: ((TVPlaybackChapterPreview, AVPlayerItem) async -> CGImage?)?
    var jellyfinHLSAudio: JellyfinHLSAudioMenu? = nil
    var onSelectJellyfinHLSAudio: ((Int, AVPlayerItem) async -> Void)? = nil
    var videoFit: PlaybackVideoFit? = nil
    var onCycleVideoFit: (() -> Void)? = nil
    var externalSubtitleTab: TVExternalSubtitleControls? = nil
    var castTab: TVPlaybackCastCredits? = nil
    var onOpenQueue: (() -> Void)?
    var onOpenWatchTogether: (() -> Void)?
    var onVideoNext: (() -> Void)?
    var onVideoPrevious: (() -> Void)?
    var titleFavorite: PlaybackTitleFavorite?
    var playbackInformationTab: PlaybackInformationView?
    var onOpenPlaybackInformation: (() -> Void)?
    var onOpenStreamingQuality: (() -> Void)?
    var onOpenChapters: (() -> Void)?
    var liveChannels: LiveChannels? = nil
    var onOpenLiveChannels: (() -> Void)? = nil
    var onOpenLiveGuide: (() -> Void)? = nil
    var onOpenLiveTimeline: (() -> Void)? = nil
    var liveRecording: LiveRecording? = nil
    var onOpenLiveRecording: (() -> Void)? = nil
    var liveFavorite: LiveFavorite? = nil
    var onSelectLiveFavorite: (() -> Void)? = nil
    var onSelectLiveChannel: ((LiveTVItem) -> Void)? = nil
    var onSelectMediaOption: ((AVMediaSelectionOption?, AVMediaSelectionGroup) -> Void)? = nil
    var showsPlaybackControls = true
    var clickpadSeekMode: TVClickpadSeekMode = .always

    struct LiveChannels: Equatable {
        let session: ServerSession
        let channelID: String
    }

    struct LiveRecording: Equatable {
        let hasTimer: Bool
        let isOpening: Bool
    }

    struct LiveFavorite: Equatable {
        let state: LiveTVGuideFavoriteState
        let updating: Bool
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        // Register Speed alongside other transport actions. AVKit can omit its built-in rate control on reopen.
        controller.speeds = []
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.showsPlaybackControls != showsPlaybackControls {
            controller.showsPlaybackControls = showsPlaybackControls
        }
        if controller.player !== player { controller.player = player }
        let coordinator = context.coordinator
        if let videoFit {
            if controller.videoGravity != videoFit.gravity { controller.videoGravity = videoFit.gravity }
            coordinator.managesVideoFit = true
        } else if coordinator.managesVideoFit {
            controller.videoGravity = .resizeAspect
            coordinator.managesVideoFit = false
        }
        coordinator.onOpenEpisodes = onOpenEpisodes
        coordinator.onOpenTimeline = onOpenTimeline
        coordinator.onCycleVideoFit = onCycleVideoFit
        coordinator.onOpenQueue = onOpenQueue
        coordinator.onOpenWatchTogether = onOpenWatchTogether
        coordinator.onVideoNext = onVideoNext
        coordinator.onVideoPrevious = onVideoPrevious
        coordinator.onSelectTitleFavorite = titleFavorite?.select
        coordinator.onOpenPlaybackInformation = onOpenPlaybackInformation
        coordinator.onOpenStreamingQuality = onOpenStreamingQuality
        coordinator.onOpenChapters = onOpenChapters
        coordinator.onOpenLiveChannels = onOpenLiveChannels
        coordinator.onOpenLiveGuide = onOpenLiveGuide
        coordinator.onOpenLiveTimeline = onOpenLiveTimeline
        coordinator.onOpenLiveRecording = onOpenLiveRecording
        coordinator.onSelectLiveFavorite = onSelectLiveFavorite
        coordinator.onSelectLiveChannel = onSelectLiveChannel
        coordinator.onSelectSpeed = onSelectSpeed
        coordinator.onSelectMediaOption = onSelectMediaOption
        let chapterItem = chapters.isEmpty && chapterPreviews.isEmpty ? nil : player.currentItem
        coordinator.chapterItem = chapterItem
        coordinator.onSelectChapter = onSelectChapter
        coordinator.onSelectJellyfinHLSAudio = onSelectJellyfinHLSAudio
        let audioItem = jellyfinHLSAudio == nil ? nil : player.currentItem
        controller.delegate = onSelectMediaOption == nil && clickpadSeekMode == .always && chapterItem == nil
            ? nil : coordinator
        coordinator.updateClickpadMode(clickpadSeekMode, on: controller)
        configureLiveOverlay(controller, coordinator: coordinator)
        if !coordinator.isSelectingJellyfinHLSAudio {
            configurePlaybackInfoTabs(controller, coordinator: coordinator)
        }
        let configuration = MenuConfiguration(speeds: speeds, selectedSpeed: selectedSpeed,
                                              showsEpisodes: onOpenEpisodes != nil, showsTimeline: onOpenTimeline != nil,
                                              videoFit: onCycleVideoFit == nil ? nil : videoFit,
                                              hasExternalSubtitlesTab: externalSubtitleTab != nil,
                                              showsQueue: onOpenQueue != nil,
                                              showsWatchTogether: onOpenWatchTogether != nil,
                                              showsVideoNext: onVideoNext != nil,
                                              showsVideoPrevious: onVideoPrevious != nil,
                                              titleFavorite: titleFavorite?.state,
                                              showsPlaybackInformation: onOpenPlaybackInformation != nil,
                                              showsStreamingQuality: onOpenStreamingQuality != nil,
                                              showsChapters: onOpenChapters != nil, chapters: chapters,
                                              chapterItem: chapterItem.map(ObjectIdentifier.init),
                                              jellyfinHLSAudio: jellyfinHLSAudio, audioItem: audioItem.map(ObjectIdentifier.init),
                                              showsLiveChannels: onOpenLiveChannels != nil,
                                              showsLiveGuide: onOpenLiveGuide != nil,
                                              showsLiveTimeline: onOpenLiveTimeline != nil, liveRecording: liveRecording,
                                              liveFavorite: liveFavorite)
        // Keep the focused native menu registered while the selected audio rendition is prepared and adopted.
        guard !coordinator.isSelectingJellyfinHLSAudio, coordinator.configuration != configuration else { return }
        coordinator.configuration = configuration

        var items: [UIMenuElement] = []
        if configuration.showsEpisodes {
            items.append(UIAction(title: String(localized: "Episodes"), image: UIImage(systemName: "rectangle.stack.badge.play"),
                                  identifier: UIAction.Identifier("playback.episodes.open")) { [weak coordinator] _ in
                coordinator?.onOpenEpisodes?()
            })
        }
        var playbackOptions: [UIAction] = []
        if configuration.showsTimeline {
            playbackOptions.append(UIAction(title: String(localized: "Playback Timeline"), image: UIImage(systemName: "film.stack"),
                                            identifier: UIAction.Identifier("playback.timeline.open")) { [weak coordinator] _ in
                coordinator?.onOpenTimeline?()
            })
        }
        if configuration.showsQueue {
            playbackOptions.append(UIAction(title: String(localized: "Playback Queue"), image: UIImage(systemName: "list.bullet.rectangle"),
                                            identifier: UIAction.Identifier("playback.queue.open")) { [weak coordinator] _ in
                coordinator?.onOpenQueue?()
            })
        }
        if configuration.showsVideoPrevious {
            playbackOptions.append(UIAction(title: String(localized: "Previous"), image: UIImage(systemName: "backward.end"),
                                            identifier: UIAction.Identifier("playback.queue.previous")) { [weak coordinator] _ in
                coordinator?.onVideoPrevious?()
            })
        }
        if configuration.showsVideoNext {
            playbackOptions.append(UIAction(title: String(localized: "Next"), image: UIImage(systemName: "forward.end"),
                                            identifier: UIAction.Identifier("playback.queue.next")) { [weak coordinator] _ in
                coordinator?.onVideoNext?()
            })
        }
        if let videoFit = configuration.videoFit {
            let zoom = UIAction(title: String(localized: LocalizedStringResource("Zoom Mode")), image: UIImage(systemName: videoFit.symbol),
                                identifier: UIAction.Identifier("playback.videoFit")) { [weak coordinator] _ in
                coordinator?.onCycleVideoFit?()
            }
            zoom.subtitle = videoFit.title
            playbackOptions.append(zoom)
        }
        let playbackInformation: UIAction? = configuration.showsPlaybackInformation
            ? UIAction(title: String(localized: "Playback Info"), image: UIImage(systemName: "info.circle"),
                       identifier: UIAction.Identifier("playback.information.open")) { [weak coordinator] _ in
                coordinator?.onOpenPlaybackInformation?()
            } : nil
        let streamingQuality: UIAction? = configuration.showsStreamingQuality
            ? UIAction(title: String(localized: "Quality"), image: UIImage(systemName: "line.3.horizontal.decrease"),
                       identifier: UIAction.Identifier("playback.quality.open")) { [weak coordinator] _ in
                coordinator?.onOpenStreamingQuality?()
            } : nil
        let catalogFavorite = configuration.titleFavorite.map { favorite in
            UIAction(title: favorite.isFavorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"),
                     image: UIImage(systemName: favorite.isFavorite ? "heart.fill" : "heart"),
                     identifier: UIAction.Identifier("playback.titleFavorite"),
                     attributes: favorite.isUpdating ? [.disabled] : []) { [weak coordinator] _ in
                coordinator?.onSelectTitleFavorite?(favorite.isFavorite)
            }
        }
        let groupsPlaybackOptions = playbackOptions.count > 1
            || (configuration.hasExternalSubtitlesTab && !playbackOptions.isEmpty)
        if groupsPlaybackOptions {
            if let playbackInformation { playbackOptions.append(playbackInformation) }
            if let streamingQuality { playbackOptions.append(streamingQuality) }
            if let catalogFavorite { playbackOptions.append(catalogFavorite) }
            // Keep the choices reachable within AVKit's visible transport slots.
            items.append(UIMenu(title: String(localized: "Playback Options"), image: UIImage(systemName: "slider.horizontal.3"),
                                identifier: UIMenu.Identifier("playback.options"), children: playbackOptions))
        } else if let action = playbackOptions.first {
            items.append(action)
        }
        if let menu = configuration.jellyfinHLSAudio, let audioItem {
            let choices = menu.tracks.map { track in
                let title = menu.title(for: track)
                return UIAction(title: title, identifier: UIAction.Identifier("playback.jellyfinAudio.\(track.id)"),
                                state: track.id == menu.selected ? .on : .off) { [weak coordinator, weak audioItem] _ in
                    guard let coordinator, let audioItem else { return }
                    Task {
                        guard !coordinator.isSelectingJellyfinHLSAudio else { return }
                        coordinator.isSelectingJellyfinHLSAudio = true
                        defer { coordinator.isSelectingJellyfinHLSAudio = false }
                        await coordinator.onSelectJellyfinHLSAudio?(track.id, audioItem)
                    }
                }
            }
            items.append(UIMenu(title: String(localized: "Audio Track"), image: UIImage(systemName: "speaker.wave.2"),
                                identifier: UIMenu.Identifier("playback.jellyfinAudio"), options: .singleSelection,
                                children: choices))
        }
        if let chapterItem, !configuration.chapters.isEmpty {
            let actions = configuration.chapters.enumerated().map { index, chapter in
                let action = UIAction(title: chapter.title, identifier: UIAction.Identifier("playback.chapters.\(index)")) {
                    [weak coordinator, weak controller, weak chapterItem] _ in
                    guard let coordinator, let controller, let chapterItem else { return }
                    Task { await coordinator.selectChapter(chapter, on: chapterItem, controller: controller) }
                }
                action.subtitle = Duration.seconds(chapter.sourceTime).formatted(.time(
                    pattern: chapter.sourceTime >= 3600 ? .hourMinuteSecond : .minuteSecond
                ))
                return action
            }
            items.append(UIMenu(title: String(localized: "Chapters"), image: UIImage(systemName: "bookmark"),
                                identifier: UIMenu.Identifier("playback.chapters"), children: actions))
        }
        if configuration.showsWatchTogether {
            items.append(UIAction(title: String(localized: "Watch Together"), image: UIImage(systemName: "person.2.wave.2"),
                                  identifier: UIAction.Identifier("playback.syncPlay.album")) { [weak coordinator] _ in
                coordinator?.onOpenWatchTogether?()
            })
        }
        if configuration.showsChapters {
            items.append(UIAction(title: String(localized: "Chapters"), image: UIImage(systemName: "bookmark"),
                                  identifier: UIAction.Identifier("silo.playback.chapters")) { [weak coordinator] _ in
                coordinator?.onOpenChapters?()
            })
        }
        if configuration.showsLiveChannels {
            items.append(UIAction(title: String(localized: "Channels"), image: UIImage(systemName: "list.bullet.rectangle"),
                                  identifier: UIAction.Identifier("playback.tvLiveChannels")) { [weak coordinator] _ in
                coordinator?.onOpenLiveChannels?()
            })
        }
        if configuration.showsLiveGuide {
            items.append(UIAction(title: String(localized: "Program Guide"), image: UIImage(systemName: "rectangle.split.3x3"),
                                  identifier: UIAction.Identifier("playback.tvLiveGuide")) { [weak coordinator] _ in
                coordinator?.onOpenLiveGuide?()
            })
        }
        if configuration.showsLiveTimeline {
            items.append(UIAction(title: String(localized: "Live TV Timeline"), image: UIImage(systemName: "clock.arrow.circlepath"),
                                  identifier: UIAction.Identifier("playback.liveTVTimeline")) { [weak coordinator] _ in
                coordinator?.onOpenLiveTimeline?()
            })
        }
        if let recording = configuration.liveRecording {
            items.append(UIAction(title: recording.hasTimer ? String(localized: "Cancel Recording") : String(localized: "Record"),
                                  image: UIImage(systemName: recording.hasTimer ? "record.circle.fill" : "record.circle"),
                                  identifier: UIAction.Identifier("playback.liveRecording"),
                                  attributes: recording.isOpening ? [.disabled] : []) { [weak coordinator] _ in
                coordinator?.onOpenLiveRecording?()
            })
        }
        if let favorite = configuration.liveFavorite {
            let title: String
            let symbol: String
            switch favorite.state {
            case .confirmed(true): (title, symbol) = (String(localized: "Unfavorite Channel"), "heart.fill")
            case .confirmed(false): (title, symbol) = (String(localized: "Favorite Channel"), "heart")
            case .unknown, .awaitingReadback: (title, symbol) = (String(localized: "Refresh Favorite Status"), "arrow.clockwise")
            }
            items.append(UIAction(title: title, image: UIImage(systemName: symbol),
                                  identifier: UIAction.Identifier("playback.tvLiveFavorite"),
                                  attributes: favorite.updating ? [.disabled] : []) { [weak coordinator] _ in
                coordinator?.onSelectLiveFavorite?()
            })
        }
        if configuration.speeds.count > 1 {
            let choices = configuration.speeds.map { speed in
                UIAction(title: speed.title, state: speed == configuration.selectedSpeed ? .on : .off) { [weak coordinator] _ in
                    coordinator?.onSelectSpeed?(speed)
                }
            }
            items.append(UIMenu(title: String(localized: "Playback Speed"), image: UIImage(systemName: "speedometer"),
                                identifier: UIMenu.Identifier("playback.speed"), options: .singleSelection,
                                children: choices))
        }
        if !groupsPlaybackOptions {
            if let playbackInformation { items.append(playbackInformation) }
            if let streamingQuality { items.append(streamingQuality) }
            if let catalogFavorite { items.append(catalogFavorite) }
        }
        controller.transportBarCustomMenuItems = items
    }

    private func configurePlaybackInfoTabs(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        if let content = externalSubtitleTab {
            if let tab = coordinator.externalSubtitleTab {
                tab.rootView = content
            } else {
                let tab = ExternalSubtitlesTabController(rootView: content)
                tab.title = String(localized: "External Subtitles")
                tab.preferredContentSize = CGSize(width: 1500, height: 380)
                coordinator.externalSubtitleTab = tab
            }
        } else {
            coordinator.externalSubtitleTab = nil
        }
        if let content = castTab {
            if let tab = coordinator.castTab {
                tab.rootView = content
            } else {
                let tab = UIHostingController(rootView: content)
                tab.title = String(localized: LocalizedStringResource("Cast & Crew"))
                tab.preferredContentSize = CGSize(width: 1500, height: 380)
                coordinator.castTab = tab
            }
        } else {
            coordinator.castTab = nil
        }
        if let item = coordinator.chapterItem, !chapterPreviews.isEmpty {
            let content = TVChapterPreviews(itemID: ObjectIdentifier(item), previews: chapterPreviews, load: { [weak item] preview in
                guard let item else { return nil }
                return await loadChapterPreview?(preview, item)
            }, select: { [weak controller, weak coordinator, weak item] chapter in
                guard let controller, let coordinator, let item else { return }
                Task { await coordinator.selectChapter(chapter, on: item, controller: controller) }
            })
            if let tab = coordinator.chapterPreviewTab {
                tab.rootView = content
            } else {
                let tab = UIHostingController(rootView: content)
                tab.title = String(localized: "Chapter Previews")
                tab.preferredContentSize = CGSize(width: 1500, height: 380)
                coordinator.chapterPreviewTab = tab
            }
        } else {
            coordinator.chapterPreviewTab = nil
        }
        if let content = playbackInformationTab, let item = player.currentItem {
            let scopedContent = TVPlaybackInformationTab(itemID: ObjectIdentifier(item), content: content)
            if let tab = coordinator.playbackInformationTab {
                tab.rootView = scopedContent
            } else {
                let tab = UIHostingController(rootView: scopedContent)
                tab.title = String(localized: "Playback Info")
                tab.preferredContentSize = CGSize(width: 1500, height: 380)
                coordinator.playbackInformationTab = tab
            }
        } else {
            coordinator.playbackInformationTab = nil
        }
        let tabs = [coordinator.externalSubtitleTab as UIViewController?, coordinator.playbackInformationTab,
                    coordinator.castTab, coordinator.chapterPreviewTab].compactMap { $0 }
        if tabs.map(ObjectIdentifier.init) != controller.customInfoViewControllers.map(ObjectIdentifier.init) {
            controller.customInfoViewControllers = tabs
        }
    }

    private func configureLiveOverlay(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        guard coordinator.liveChannels != liveChannels else { return }
        coordinator.liveChannels = liveChannels
        guard let liveChannels else {
            controller.customOverlayViewController = nil
            return
        }

        // AVKit owns the remote swipe and the overlay presentation. The picker itself is SwiftUI.
        let picker = LiveTVChannelPicker(client: LiveTVClient(session: liveChannels.session),
            currentChannelID: liveChannels.channelID, closeOverlay: { [weak controller] in
                controller?.customOverlayViewController?.dismiss(animated: true)
            }) { [weak controller, weak coordinator] channel in
                controller?.customOverlayViewController?.dismiss(animated: true) {
                    coordinator?.onSelectLiveChannel?(channel)
                }
            }
        let overlay = UIHostingController(rootView: picker)
        overlay.view.backgroundColor = .clear
        controller.customOverlayViewController = overlay
    }

    struct MenuConfiguration: Equatable {
        let speeds: [PlaybackVideoSpeed]
        let selectedSpeed: PlaybackVideoSpeed
        let showsEpisodes: Bool
        let showsTimeline: Bool
        let videoFit: PlaybackVideoFit?
        let hasExternalSubtitlesTab: Bool
        let showsQueue: Bool
        let showsWatchTogether: Bool
        let showsVideoNext: Bool
        let showsVideoPrevious: Bool
        let titleFavorite: PlaybackTitleFavorite.State?
        let showsPlaybackInformation: Bool
        let showsStreamingQuality: Bool
        let showsChapters: Bool
        let chapters: [TVPlaybackChapter]
        let chapterItem: ObjectIdentifier?
        let jellyfinHLSAudio: JellyfinHLSAudioMenu?
        let audioItem: ObjectIdentifier?
        let showsLiveChannels: Bool
        let showsLiveGuide: Bool
        let showsLiveTimeline: Bool
        let liveRecording: LiveRecording?
        let liveFavorite: LiveFavorite?
    }

    @MainActor
    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        var configuration: MenuConfiguration?
        var managesVideoFit = false
        weak var chapterItem: AVPlayerItem? {
            didSet {
                if oldValue !== chapterItem { clearChapterResume() }
            }
        }
        var onSelectChapter: ((TVPlaybackChapter, AVPlayerItem) async -> Void)?
        var onSelectJellyfinHLSAudio: ((Int, AVPlayerItem) async -> Void)?
        var isSelectingJellyfinHLSAudio = false
        private weak var seekingChapterItem: AVPlayerItem?
        private var chapterResume: ChapterResume?
        private var chapterResumeObservation: NSKeyValueObservation?

        private struct ChapterResume {
            let id = UUID()
            weak var item: AVPlayerItem?
            let previousTime: CMTime
            let selectedTime: CMTime
        }

        func selectChapter(_ chapter: TVPlaybackChapter, on item: AVPlayerItem, controller: AVPlayerViewController) async {
            guard chapterItem === item, let player = controller.player, player.currentItem === item,
                  seekingChapterItem == nil, let onSelectChapter else { return }
            clearChapterResume()
            let previousTime = player.currentTime()
            let wasPaused = player.timeControlStatus == .paused
            // Keep AVKit from committing a scrub while this exact chapter seek is in flight.
            seekingChapterItem = item
            updateClickpadAvailability(on: controller)
            defer {
                seekingChapterItem = nil
                updateClickpadAvailability(on: controller)
            }
            await onSelectChapter(chapter, item)
            let selectedTime = player.currentTime()
            guard wasPaused, player.timeControlStatus == .paused, player === controller.player,
                  chapterItem === item, player.currentItem === item, previousTime.seconds.isFinite,
                  selectedTime.seconds.isFinite, abs((selectedTime - previousTime).seconds) > 0.01 else { return }
            let pending = ChapterResume(item: item, previousTime: previousTime, selectedTime: selectedTime)
            chapterResume = pending
            let resumeID = pending.id
            chapterResumeObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, change in
                guard change.newValue == .playing else { return }
                Task { @MainActor in
                    guard let self, self.chapterResume?.id == resumeID else { return }
                    self.clearChapterResume()
                }
            }
        }

        private func clearChapterResume() {
            chapterResume = nil
            chapterResumeObservation = nil
        }

        nonisolated func playerViewController(_ controller: AVPlayerViewController,
                                              timeToSeekAfterUserNavigatedFrom oldTime: CMTime,
                                              to targetTime: CMTime) -> CMTime {
            guard Thread.isMainThread else { return targetTime }
            return MainActor.assumeIsolated {
                guard let pending = chapterResume, let item = pending.item, chapterItem === item,
                      let player = controller.player, player.currentItem === item else { return targetTime }
                clearChapterResume()
                // AVKit can round its abandoned cursor to milliseconds when it resumes after a paused chapter jump.
                let tolerance = 0.005
                guard abs((targetTime - pending.previousTime).seconds) < tolerance,
                      abs((oldTime - pending.selectedTime).seconds) < tolerance,
                      abs((player.currentTime() - pending.selectedTime).seconds) < tolerance else { return targetTime }
                return pending.selectedTime
            }
        }

        var liveChannels: LiveChannels?
        var externalSubtitleTab: ExternalSubtitlesTabController?
        var castTab: UIHostingController<TVPlaybackCastCredits>?
        fileprivate var chapterPreviewTab: UIHostingController<TVChapterPreviews>?
        fileprivate var playbackInformationTab: UIHostingController<TVPlaybackInformationTab>?
        var onOpenEpisodes: (() -> Void)?
        var onOpenTimeline: (() -> Void)?
        var onCycleVideoFit: (() -> Void)?
        var onOpenQueue: (() -> Void)?
        var onOpenWatchTogether: (() -> Void)?
        var onVideoNext: (() -> Void)?
        var onVideoPrevious: (() -> Void)?
        var onSelectTitleFavorite: ((Bool) -> Void)?
        var onOpenPlaybackInformation: (() -> Void)?
        var onOpenStreamingQuality: (() -> Void)?
        var onOpenChapters: (() -> Void)?
        var onOpenLiveChannels: (() -> Void)?
        var onOpenLiveGuide: (() -> Void)?
        var onOpenLiveTimeline: (() -> Void)?
        var onOpenLiveRecording: (() -> Void)?
        var onSelectLiveFavorite: (() -> Void)?
        var onSelectLiveChannel: ((LiveTVItem) -> Void)?
        var onSelectSpeed: ((PlaybackVideoSpeed) -> Void)?
        var onSelectMediaOption: ((AVMediaSelectionOption?, AVMediaSelectionGroup) -> Void)?

        private var clickpadMode = TVClickpadSeekMode.always
        private var transportVisible = false
        private weak var observedClickpadPlayer: AVPlayer?
        private var clickpadObservation: NSKeyValueObservation?

        func updateClickpadMode(_ mode: TVClickpadSeekMode, on controller: AVPlayerViewController) {
            clickpadMode = mode
            let observedPlayer = mode == .pausedOnly ? controller.player : nil
            if observedClickpadPlayer !== observedPlayer {
                observedClickpadPlayer = observedPlayer
                clickpadObservation = observedPlayer?.observe(\.timeControlStatus) { [weak self, weak controller] _, _ in
                    Task { @MainActor in
                        guard let controller else { return }
                        self?.updateClickpadAvailability(on: controller)
                    }
                }
            }
            updateClickpadAvailability(on: controller)
        }

        private func updateClickpadAvailability(on controller: AVPlayerViewController) {
            let blocksSeeking: Bool
            switch clickpadMode {
            case .always:
                blocksSeeking = false
            case .controlsVisible:
                blocksSeeking = !transportVisible
            case .pausedOnly:
                blocksSeeking = !transportVisible || controller.player?.timeControlStatus != .paused
            }
            let ownsChapterSeek = seekingChapterItem != nil && seekingChapterItem === controller.player?.currentItem
            let requiresLinearPlayback = blocksSeeking || ownsChapterSeek
            if controller.requiresLinearPlayback != requiresLinearPlayback {
                controller.requiresLinearPlayback = requiresLinearPlayback
            }
        }

        func playerViewController(_ playerViewController: AVPlayerViewController,
                                  willTransitionToVisibilityOfTransportBar visible: Bool,
                                  with coordinator: AVPlayerViewControllerAnimationCoordinator) {
            if !visible {
                transportVisible = false
                updateClickpadAvailability(on: playerViewController)
            }
            coordinator.addCoordinatedAnimations(nil) { [weak self, weak playerViewController] completed in
                guard completed, let self, let playerViewController else { return }
                transportVisible = visible
                updateClickpadAvailability(on: playerViewController)
            }
        }

        func playerViewController(_ playerViewController: AVPlayerViewController, didSelect mediaSelectionOption: AVMediaSelectionOption?,
                                  in mediaSelectionGroup: AVMediaSelectionGroup) {
            onSelectMediaOption?(mediaSelectionOption, mediaSelectionGroup)
        }
    }
}
private struct TVPlaybackInformationTab: View {
    let itemID: ObjectIdentifier
    let content: PlaybackInformationView

    var body: some View { content.id(itemID) }
}

private struct TVChapterPreviews: View {
    let itemID: ObjectIdentifier
    let previews: [TVPlaybackChapterPreview]
    let load: (TVPlaybackChapterPreview) async -> CGImage?
    let select: (TVPlaybackChapter) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 32) {
                ForEach(previews) { preview in
                    TVChapterPreviewCard(preview: preview, load: load) { select(preview.chapter) }
                }
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 28)
        }
        .scrollIndicators(.hidden)
        .focusSection()
        .id(itemID)
    }
}

private struct TVChapterPreviewCard: View {
    let preview: TVPlaybackChapterPreview
    let load: (TVPlaybackChapterPreview) async -> CGImage?
    let select: () -> Void
    @State private var image: CGImage?
    private let width: CGFloat = 256

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    } else {
                        Color.secondary.opacity(0.24)
                    }
                }
                .frame(width: width, height: width * 9 / 16)
                .clipped()
                Text(preview.chapter.title)
                    .font(.callout)
                    .lineLimit(1)
                Text(Duration.seconds(preview.chapter.sourceTime), format: .time(
                    pattern: preview.chapter.sourceTime >= 3600 ? .hourMinuteSecond : .minuteSecond))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(width: width, alignment: .leading)
            .padding(10)
        }
        .buttonStyle(.card)
        .accessibilityIdentifier("playback.chapterPreviews.\(preview.id)")
        .task(id: preview.artwork) {
            image = nil
            let loaded = await load(preview)
            if !Task.isCancelled { image = loaded }
        }
    }
}

@MainActor
final class ExternalSubtitlesTabController: UIHostingController<TVExternalSubtitleControls> {
    private var containsFocusedContent = false

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        updateContentFocus(context.nextFocusedItem.map { contains($0) } ?? false)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        updateContentFocus(false)
    }

    private func updateContentFocus(_ focused: Bool) {
        guard containsFocusedContent != focused else { return }
        containsFocusedContent = focused
        rootView.onContentFocus(focused)
    }
}

#endif
