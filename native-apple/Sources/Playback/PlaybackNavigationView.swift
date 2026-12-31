import SwiftUI

struct PlaybackNavigationView: View {
    @Environment(\.dismiss) private var dismiss
    #if os(tvOS)
    @AppStorage(VideoPlaybackTimePreferences.storageKey) private var playbackTimeData = Data()
    @State private var hasStagedPreview = false
    #endif
    let session: NativePlayerSession
    private let seeksBackwardOnSelect: Bool
    private let insideNavigationStack: Bool
    private let onFullScreenPreview: ((CGImage?) -> Void)?
    private var playbackSkips = PlaybackSkipPreferences()
    @State private var position: Double
    @State private var cachedImages: [ImageKey: CGImage] = [:]
    @State private var isJumping = false

    private enum ImageKey: Hashable {
        case remote(PlaybackPreviewImage)
        case local(Double)
    }

    private struct PreviewFrame: Equatable {
        let key: ImageKey
        let sourceRect: CGRect?
    }

    #if os(tvOS)
    private struct FullPreviewFrame: Equatable {
        let frame: PreviewFrame
        let sheet: CGImage

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.frame == rhs.frame && lhs.sheet === rhs.sheet
        }
    }
    #endif

    private struct PreviewSlot: Identifiable {
        let id: Int
        let frame: PreviewFrame?

        var accessibilityIdentifier: String {
            switch id {
            case -1: "playback.timeline.preview.previous"
            case 1: "playback.timeline.preview.next"
            default: "playback.timeline.preview"
            }
        }
    }

    init(session: NativePlayerSession, seeksBackwardOnSelect: Bool = false, insideNavigationStack: Bool = false,
         onFullScreenPreview: ((CGImage?) -> Void)? = nil) {
        self.session = session
        self.seeksBackwardOnSelect = seeksBackwardOnSelect
        self.insideNavigationStack = insideNavigationStack
        self.onFullScreenPreview = onFullScreenPreview
        let duration = session.navigationDuration ?? session.navigationPosition
        _position = State(initialValue: min(session.navigationPosition, duration))
    }

    var body: some View {
        let mode = storyboardMode
        let images = cachedImages
        let presentsFullPreview = mode == .full && onFullScreenPreview != nil
        #if os(tvOS)
        let slots = presentsFullPreview && !hasStagedPreview ? [] : previewSlots(mode: mode)
        let fullPreview: FullPreviewFrame? = if presentsFullPreview, let frame = slots.first?.frame,
                                               let sheet = images[frame.key] {
            FullPreviewFrame(frame: frame, sheet: sheet)
        } else {
            nil
        }
        #else
        let slots = previewSlots(mode: mode)
        #endif
        let keys = previewKeys(for: slots)
        let navigation = Group {
            List {
                if let duration = session.navigationDuration {
                    Section {
                        if !presentsFullPreview { previewRow(slots, images: images, duration: duration) }
                        VStack(spacing: 8) {
                            #if os(tvOS)
                            if compactPreviewLayout(for: slots) != nil {
                                ProgressView(value: position, total: duration)
                                    .progressViewStyle(.linear)
                                    .accessibilityHidden(true)
                            }
                            #endif
                            HStack {
                                Text(Duration.seconds(position), format: .time(pattern: .hourMinuteSecond))
                                    .accessibilityIdentifier("playback.timeline.elapsed")
                                    .monospacedDigit()
                                Spacer()
                                Text(Duration.seconds(duration), format: .time(pattern: .hourMinuteSecond))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .accessibilityIdentifier("playback.timeline.duration")
                            }
                        }
                        #if os(iOS)
                        Slider(value: $position, in: 0...duration) { Text("Playback Position") }
                            .accessibilityValue(Duration.seconds(position).formatted(.time(pattern: .hourMinuteSecond)))
                        #endif
                        if seeksBackwardOnSelect {
                            skipBackwardButton
                            if mode == .disabled || preview != nil {
                                Button("Preview Earlier", systemImage: "backward.frame", action: previewEarlier)
                                    .accessibilityIdentifier("playback.timeline.previewEarlier")
                            }
                        }
                        HStack {
                            if !seeksBackwardOnSelect { skipBackwardButton }
                            Button(playbackSkips.forward.title(for: .forward), systemImage: playbackSkips.forward.symbol(for: .forward)) {
                                stagePosition(min(duration, position + playbackSkips.offset(for: .forward)))
                            }
                            .accessibilityIdentifier("playback.timeline.skipForward")
                        }
                        .buttonStyle(.borderless)
                        Button("Jump to Position", systemImage: "location") { jump(to: position) }
                    }
                }

                if !session.navigation.chapters.isEmpty {
                    Section("Chapters") {
                        if !session.request.isAudio {
                            HStack {
                                if let previous = session.navigation.previousChapter(at: position) {
                                    Button("Previous", systemImage: "backward.end") { position = previous.start }
                                }
                                if let next = session.navigation.nextChapter(after: position) {
                                    Button("Next", systemImage: "forward.end") { position = next.start }
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                        ForEach(Array(session.navigation.chapters.enumerated()), id: \.element.id) { index, chapter in
                            Button {
                                jump(to: chapter.start, fencesMarkerPrompts: true)
                            } label: {
                                LabeledContent {
                                    Text(Duration.seconds(chapter.start), format: .time(pattern: .hourMinuteSecond))
                                        .monospacedDigit()
                                } label: {
                                    Text(chapter.title)
                                }
                            }
                            .accessibilityIdentifier("playback.timeline.chapter.\(index)")
                        }
                    }
                }
            }
            .disabled(isJumping)
            .navigationTitle(session.request.isAudio ? Text("Chapters") : Text("Playback Timeline"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .disabled(isJumping)
                }
            }
            .task(id: keys) {
                let needed = Set(keys)
                cachedImages = cachedImages.filter { needed.contains($0.key) }
                guard keys.contains(where: { cachedImages[$0] == nil }) else { return }
                // Dragging over the same sprite sheet only crops the cached image.
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                for key in keys where cachedImages[key] == nil {
                    let image = await loadImage(for: key)
                    guard !Task.isCancelled else { return }
                    cachedImages[key] = image
                }
            }
            #if os(tvOS)
            .onChange(of: fullPreview) { _, loaded in
                onFullScreenPreview?(loaded.flatMap { PlaybackNavigationImages.crop($0.sheet, to: $0.frame.sourceRect) })
            }
            #endif
        }
        if insideNavigationStack {
            navigation
            #if os(tvOS)
                .onExitCommand { if !isJumping { dismiss() } }
            #endif
        } else {
            NavigationStack { navigation }
                .interactiveDismissDisabled(isJumping)
        }
    }

    private var skipBackwardButton: some View {
        Button(playbackSkips.backward.title(for: .backward), systemImage: playbackSkips.backward.symbol(for: .backward)) {
            if seeksBackwardOnSelect {
                let offset = playbackSkips.offset(for: .backward)
                seekAndDismiss { await session.seekRelative(by: offset, fencesMarkerPrompts: true) }
            } else {
                previewEarlier()
            }
        }
        .accessibilityIdentifier("playback.timeline.skipBack")
    }

    private func previewEarlier() {
        stagePosition(max(0, position + playbackSkips.offset(for: .backward)))
    }

    private func stagePosition(_ target: Double) {
        #if os(tvOS)
        if seeksBackwardOnSelect {
            let layout = storyboardLayout
            let shouldPause = layout.pauseWhileScrubbing && layout.storyboard.mode.showsPreview
                && session.navigation.preview(at: target) != nil
            session.pauseForNavigation(when: shouldPause)
            hasStagedPreview = true
        }
        #endif
        position = target
    }

    private var preview: PlaybackPreview? { session.navigation.preview(at: position) }

    private func previewFrame(at position: Double) -> PreviewFrame? {
        if let preview = session.navigation.preview(at: position) {
            return PreviewFrame(key: .remote(preview.image), sourceRect: preview.sourceRect)
        }
        guard session.offersLocalPreviews else { return nil }
        return PreviewFrame(key: .local(position.rounded(.down)), sourceRect: nil)
    }

    #if os(tvOS)
    private var storyboardLayout: VideoPlaybackTimeLayout {
        VideoPlaybackTimePreferences(data: playbackTimeData).layout(for: session.request.accountID)
    }
    #endif

    private var storyboardMode: VideoTimelineStoryboardMode {
        #if os(tvOS)
        if seeksBackwardOnSelect {
            return storyboardLayout.storyboard.mode
        }
        #endif
        return .single
    }

    private func previewSlots(mode: VideoTimelineStoryboardMode) -> [PreviewSlot] {
        guard mode.showsPreview else { return [] }
        #if os(tvOS)
        if mode == .strip, case .grid = session.navigation.previewManifest, let duration = session.navigationDuration {
            let interval = playbackSkips.offset(for: .forward)
            return (-1...1).map { offset in
                let target = position + Double(offset) * interval
                return PreviewSlot(id: offset, frame: (0...duration).contains(target) ? previewFrame(at: target) : nil)
            }
        }
        #endif
        return [PreviewSlot(id: 0, frame: previewFrame(at: position))]
    }

    private func previewKeys(for slots: [PreviewSlot]) -> [ImageKey] {
        var seen: Set<ImageKey> = []
        return slots.sorted { abs($0.id) < abs($1.id) }
            .compactMap { $0.frame?.key }
            .filter { seen.insert($0).inserted }
    }

    @ViewBuilder
    private func previewRow(_ slots: [PreviewSlot], images: [ImageKey: CGImage], duration: Double) -> some View {
        #if os(tvOS)
        if let layout = compactPreviewLayout(for: slots) {
            let size = layout.size
            let spacing: CGFloat = 12
            let filmstrip = slots.count > 1
            let groupWidth = size.width * CGFloat(slots.count) + spacing * CGFloat(slots.count - 1)
            let followsPosition = storyboardLayout.storyboard.followsPosition

            GeometryReader { geometry in
                let trackWidth = geometry.size.width
                let halfGroup = min(trackWidth, groupWidth) / 2
                let fraction = CGFloat(min(1, max(0, position / duration)))
                let thumbX = trackWidth * fraction
                let center = followsPosition ? min(trackWidth - halfGroup, max(halfGroup, thumbX)) : trackWidth / 2

                HStack(spacing: spacing) {
                    ForEach(slots) { slot in
                        Color.clear
                            .frame(width: size.width, height: size.height)
                            .overlay {
                                if slot.frame != nil {
                                    previewImage(for: slot, images: images, maximumHeight: size.height)
                                }
                            }
                            .clipShape(.rect(cornerRadius: filmstrip ? 8 : 0))
                            .overlay {
                                if filmstrip && slot.id == 0 {
                                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3)
                                        .accessibilityHidden(true)
                                }
                            }
                    }
                }
                .frame(width: groupWidth, height: size.height)
                .position(x: center, y: size.height / 2)
            }
            .frame(height: size.height)
            .padding(layout.spacing)
        } else {
            singlePreview(in: slots, images: images)
        }
        #else
        singlePreview(in: slots, images: images)
        #endif
    }

    #if os(tvOS)
    private func compactPreviewLayout(for slots: [PreviewSlot]) -> (size: CGSize, spacing: EdgeInsets)? {
        guard seeksBackwardOnSelect, let pictureSize = slots.compactMap({ $0.frame?.sourceRect?.size }).first else { return nil }
        let storyboard = storyboardLayout.storyboard
        guard storyboard.mode.showsCompactOptions else { return nil }
        let bounds = slots.count > 1 ? CGSize(width: 176, height: 135) : CGSize(width: 540, height: 250)
        guard let fitted = VideoTimelineStoryboardGeometry.fullPictureFrame(
            in: CGRect(origin: .zero, size: bounds), pictureSize: pictureSize
        ) else { return nil }
        let range = VideoTimelineStoryboardPreferences.sizeRange
        let fraction = CGFloat(storyboard.sizePercent - range.lowerBound) / CGFloat(range.upperBound - range.lowerBound)
        // Keep even the smallest previews legible in the compact Timeline.
        let scale = 0.5 + fraction / 2
        let size = CGSize(width: fitted.width * scale, height: fitted.height * scale)
        // Reserve the travel above the time controls so changing distance only moves the picture.
        let travel = max(0, min(40, size.height, 280 - size.height))
        let lift = travel * CGFloat(storyboard.distancePercent) / 100
        return (size, EdgeInsets(top: travel - lift, leading: 0, bottom: lift, trailing: 0))
    }
    #endif

    @ViewBuilder
    private func singlePreview(in slots: [PreviewSlot], images: [ImageKey: CGImage]) -> some View {
        if let slot = slots.first, slot.frame != nil {
            previewImage(for: slot, images: images)
        }
    }

    @ViewBuilder
    private func previewImage(for slot: PreviewSlot, images: [ImageKey: CGImage], maximumHeight: CGFloat = 180) -> some View {
        if let frame = slot.frame, let image = images[frame.key], let result = PlaybackNavigationImages.crop(image, to: frame.sourceRect) {
            Image(result, scale: 1, label: Text("Seek Preview"))
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: maximumHeight)
                .accessibilityIdentifier(slot.accessibilityIdentifier)
        } else {
            Color.secondary.opacity(0.12)
                .frame(height: min(130, maximumHeight))
                .accessibilityHidden(true)
        }
    }

    private func loadImage(for key: ImageKey) async -> CGImage? {
        switch key {
        case .remote(let image): await session.navigationPreview(for: image)
        case .local(let position): await session.localNavigationPreview(at: position)
        }
    }

    private func jump(to position: Double, fencesMarkerPrompts: Bool = false) {
        seekAndDismiss { await session.seekFromNavigation(to: position, fencesMarkerPrompts: fencesMarkerPrompts) }
    }

    private func seekAndDismiss(_ seek: @escaping @MainActor () async -> Void) {
        guard !isJumping else { return }
        isJumping = true
        Task {
            await seek()
            dismiss()
        }
    }
}
