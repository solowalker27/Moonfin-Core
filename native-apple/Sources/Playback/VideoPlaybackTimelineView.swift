import SwiftUI

struct VideoTimelineFullStoryboardCover: View {
    let image: CGImage
    let onVisible: () -> Void

    var body: some View {
        GeometryReader { geometry in
            if let picture = VideoTimelineStoryboardGeometry.fullPictureFrame(
                in: CGRect(origin: .zero, size: geometry.size),
                pictureSize: CGSize(width: image.width, height: image.height)
            ) {
                Color.black.accessibilityHidden(true)
                Image(image, scale: 1, label: Text("Seek Preview"))
                    .resizable()
                    .frame(width: picture.width, height: picture.height)
                    .position(x: picture.midX, y: picture.midY)
                    .accessibilityIdentifier("playback.videoTimeline.storyboard.full")
                    .onAppear(perform: onVisible)
            }
        }
        .allowsHitTesting(false)
    }
}

#if os(iOS)
struct VideoTimelineStoryboardRequest: Hashable {
    let scope: UUID
    let position: Double

    init?(scope: UUID?, isEditing: Bool, position: Double?, range: ClosedRange<Double>) {
        guard isEditing, let scope, let position, position.isFinite,
              range.lowerBound.isFinite, range.upperBound.isFinite, range.upperBound > range.lowerBound,
              range.contains(position) else { return nil }
        self.scope = scope
        self.position = position
    }

    func canKeepVisible(during request: Self?) -> Bool { scope == request?.scope }
}

struct VideoTimelineStoryboardSource {
    let scope: UUID
    let sourceDuration: Double?
    let thumbnail: (Double) async -> CGImage?
    let filmstrip: ([Double]) async -> [Double: CGImage]
    var scrubActions: VideoTimelineScrubActions? = nil
}

struct VideoTimelineFullStoryboardFrame {
    let scope: UUID
    let image: CGImage
    let scrubID: UUID?
    var onVisible: (() -> Void)? = nil

    func canPresent(on scope: UUID?, whileDragging: Bool) -> Bool { whileDragging && self.scope == scope }

    func notifyVisible(ifCurrent current: Self?) {
        guard let scrubID, scrubID == current?.scrubID, scope == current?.scope else { return }
        onVisible?()
    }
}

struct VideoTimelineCompactStoryboardFrame: Equatable {
    let request: VideoTimelineStoryboardRequest
    let image: CGImage
    let center: CGRect
    let track: CGRect
    let source: VideoTimelineStoryboardSource?
    let slots: [VideoTimelineStoryboardStripSlot]
    let isFilmstrip: Bool
    let scrubID: UUID?
    var onVisible: (() -> Void)? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.request == rhs.request && lhs.image === rhs.image && lhs.center == rhs.center
            && lhs.track == rhs.track && lhs.source?.scope == rhs.source?.scope
            && lhs.isFilmstrip == rhs.isFilmstrip && lhs.scrubID == rhs.scrubID
            && lhs.slots.elementsEqual(rhs.slots) {
                $0.index == $1.index && $0.frame == $1.frame && $0.position == $1.position
            }
    }

    func canPresent(on scope: UUID?, whileDragging: Bool) -> Bool {
        whileDragging && request.scope == scope
    }

    func notifyVisible(ifCurrent current: Self?) {
        guard let scrubID, scrubID == current?.scrubID, request.scope == current?.request.scope else { return }
        onVisible?()
    }

    @MainActor @ViewBuilder
    func tiles(relativeTo origin: CGPoint = .zero, onVisible: @escaping () -> Void) -> some View {
        if let source, !slots.isEmpty {
            VideoTimelineStoryboardStrip(request: request, slots: slots, source: source)
                .frame(width: track.width + 2 * VideoTimelineStoryboardGeometry.stripOverflow, height: center.height)
                .clipped()
                .position(x: track.midX - origin.x, y: track.minY + center.midY - origin.y)
        }
        Image(image, scale: 1, label: Text("Seek Preview"))
            .resizable()
            .scaledToFit()
            .frame(width: center.width, height: center.height)
            .clipShape(.rect(cornerRadius: 8))
            .overlay {
                if isFilmstrip {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .accessibilityIdentifier("playback.videoTimeline.storyboard")
            .position(x: track.minX + center.midX - origin.x, y: track.minY + center.midY - origin.y)
            .onAppear(perform: onVisible)
    }
}

struct VideoTimelineScrubActions {
    let begin: () -> UUID?
    let previewReady: (UUID) -> Void
    let seek: (UUID, Double) async -> Void
    let cancel: (UUID) -> Void
}

struct VideoPlaybackTimelineOverlay: View {
    @AppStorage(VideoPlaybackTimePreferences.storageKey) private var data = Data()
    let accountID: String?
    let isVisible: Bool
    var presentsDefaultTimeline = false
    var actionBounds: Anchor<CGRect>? = nil
    let sample: () -> VideoPlaybackTimelineSample?
    let seek: (Double) async -> Void
    var storyboard: VideoTimelineStoryboardSource? = nil
    var scrubActions: VideoTimelineScrubActions? = nil
    var fullStoryboard: Binding<VideoTimelineFullStoryboardFrame?>? = nil
    var compactStoryboard: Binding<VideoTimelineCompactStoryboardFrame?>? = nil
    let onInteraction: (PlaybackSurfaceInteraction) -> Void

    var body: some View {
        let layout = VideoPlaybackTimePreferences(data: data).layout(for: accountID)
        let previewsEnabled = layout.storyboard.mode.showsPreview
        if (layout.isEnabled || presentsDefaultTimeline), isVisible {
            GeometryReader { geometry in
                let isWide = geometry.size.width > geometry.size.height
                // The iPhone action bar can wrap to two rows in portrait.
                let topInset = max(110, actionBounds.map { geometry[$0].maxY } ?? 0)
                let bottomReserve = min(150, geometry.size.height / 5)
                // Reserve space for AVKit's play, rewind, and fast-forward controls in landscape.
                let sideLane = (geometry.size.width - 390) / 2
                let width = isWide ? max(144, sideLane - 16) : geometry.size.width - 32
                VideoPlaybackTimelineView(layout: layout, sample: sample, seek: seek,
                                          storyboard: previewsEnabled ? storyboard : nil,
                                          scrubActions: previewsEnabled && layout.pauseWhileScrubbing ? scrubActions : nil,
                                          fullStoryboard: fullStoryboard, compactStoryboard: compactStoryboard,
                                          previewAreaHeight: geometry.size.height - topInset - bottomReserve,
                                          onInteraction: onInteraction)
                    .frame(width: max(1, min(width, 460)))
                    .frame(maxWidth: .infinity, alignment: isWide ? .leading : .center)
                    .padding(.leading, isWide ? 16 : 0)
                    .padding(.top, topInset)
            }
        }
    }
}

private struct VideoPlaybackTimelineView: View {
    private struct StoryboardLoad: Hashable {
        let request: VideoTimelineStoryboardRequest?
        let fullScreen: Bool
    }

    private static let trackInset: CGFloat = 16
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    private var skips = PlaybackSkipPreferences()
    @State private var target: Double?
    @State private var isEditing = false
    @State private var isSeeking = false
    @State private var activeScrub: (id: UUID, actions: VideoTimelineScrubActions)?
    @State private var storyboardFrame: (request: VideoTimelineStoryboardRequest, image: CGImage)?

    let layout: VideoPlaybackTimeLayout
    let sample: () -> VideoPlaybackTimelineSample?
    let seek: (Double) async -> Void
    let storyboard: VideoTimelineStoryboardSource?
    let scrubActions: VideoTimelineScrubActions?
    let fullStoryboard: Binding<VideoTimelineFullStoryboardFrame?>?
    let compactStoryboard: Binding<VideoTimelineCompactStoryboardFrame?>?
    let previewAreaHeight: CGFloat
    let onInteraction: (PlaybackSurfaceInteraction) -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            if let current = sample() {
                let request = VideoTimelineStoryboardRequest(scope: storyboard?.scope, isEditing: isEditing,
                                                             position: target, range: current.seekRange)
                let fullScreen = layout.storyboard.mode == .full && fullStoryboard != nil
                card(current, at: context.date)
                    .overlay {
                        if !fullScreen { storyboardPreview(for: request, timeline: current) }
                    }
                    .task(id: StoryboardLoad(request: request, fullScreen: fullScreen)) {
                        guard let request, let storyboard else {
                            clearStoryboard()
                            return
                        }
                        if fullScreen { clearCompactStoryboard() }
                        else if fullStoryboard?.wrappedValue != nil { fullStoryboard?.wrappedValue = nil }
                        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                        let image = await storyboard.thumbnail(request.position)
                        guard !Task.isCancelled, isEditing else { return }
                        if fullScreen {
                            let scrub = activeScrub
                            fullStoryboard?.wrappedValue = image.map { image in
                                VideoTimelineFullStoryboardFrame(scope: request.scope, image: image, scrubID: scrub?.id,
                                                                 onVisible: scrub.map { held in
                                                                     { held.actions.previewReady(held.id) }
                                                                 })
                            }
                        } else if let image {
                            storyboardFrame = (request, image)
                        } else {
                            clearCompactStoryboard()
                        }
                    }
                    .onDisappear {
                        clearStoryboard()
                        if isEditing {
                            isEditing = false
                            target = nil
                            onInteraction(.drag(false))
                            cancelScrub()
                        }
                    }
            }
        }
    }

    private func card(_ current: VideoPlaybackTimelineSample, at date: Date) -> some View {
        let position = min(current.duration, target ?? current.position)
        let clock = VideoPlaybackTimeClock(position: position, duration: current.duration, rate: current.rate,
                                           now: date, locale: locale)
        return VStack(spacing: 2) {
            labels(VideoPlaybackTimeLayout.Position.above, clock: clock)
            Slider(value: Binding(get: {
                let position = target ?? sample()?.position ?? current.position
                return min(current.seekRange.upperBound, max(current.seekRange.lowerBound, position))
            }, set: updateTarget), in: current.seekRange, onEditingChanged: edit) {
                Text("Playback Position")
            }
            .accessibilityValue(MusicPlaybackTimeDisplay.duration(position))
            .accessibilityIdentifier("playback.videoTimeline.slider")
            .disabled(isSeeking)
            labels(VideoPlaybackTimeLayout.Position.below, clock: clock)
        }
        .padding(.horizontal, Self.trackInset)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
    }

    @ViewBuilder
    private func storyboardPreview(for request: VideoTimelineStoryboardRequest?, timeline: VideoPlaybackTimelineSample) -> some View {
        if let request, let storyboardFrame, storyboardFrame.request.canKeepVisible(during: request) {
            GeometryReader { geometry in
                let previewTop = geometry.size.height + 8
                let range = timeline.seekRange
                let fraction = (request.position - range.lowerBound) / (range.upperBound - range.lowerBound)
                let trackWidth = geometry.size.width - 2 * Self.trackInset
                let reversed = layoutDirection == .rightToLeft
                if let frame = VideoTimelineStoryboardGeometry.frame(
                    trackWidth: trackWidth,
                    availableHeight: previewAreaHeight - previewTop,
                    imageAspect: CGFloat(storyboardFrame.image.height) / CGFloat(storyboardFrame.image.width),
                    seekFraction: reversed ? 1 - fraction : fraction,
                    preferences: layout.storyboard
                ) {
                    let isFilmstrip = layout.storyboard.mode == .strip
                    let slots = isFilmstrip && storyboardFrame.request == request ? VideoTimelineStoryboardGeometry.stripSlots(
                        center: frame, trackWidth: trackWidth, position: request.position,
                        duration: storyboard?.sourceDuration ?? timeline.duration,
                        skipInterval: Double(skips.forward.rawValue), reversed: reversed
                    ) : []
                    let origin = compactStoryboard == nil ? .zero : geometry.frame(in: .global).origin
                    let scrub = activeScrub
                    let preview = VideoTimelineCompactStoryboardFrame(
                        request: request, image: storyboardFrame.image, center: frame,
                        track: CGRect(x: origin.x + Self.trackInset, y: origin.y + previewTop, width: trackWidth, height: frame.height),
                        source: storyboard, slots: slots, isFilmstrip: isFilmstrip, scrubID: scrub?.id,
                        onVisible: scrub.map { held in { held.actions.previewReady(held.id) } }
                    )
                    if let compactStoryboard {
                        Color.clear
                            .onChange(of: preview, initial: true) { _, frame in compactStoryboard.wrappedValue = frame }
                            .onDisappear {
                                if compactStoryboard.wrappedValue == preview { compactStoryboard.wrappedValue = nil }
                            }
                    } else {
                        preview.tiles {
                            if isEditing, let activeScrub { activeScrub.actions.previewReady(activeScrub.id) }
                        }
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func labels(_ positions: [VideoPlaybackTimeLayout.Position], clock: VideoPlaybackTimeClock) -> some View {
        if positions.contains(where: { layout[$0] != .none }) {
            HStack(spacing: 6) {
                ForEach(Array(positions.enumerated()), id: \.element) { index, position in
                    let alignment: Alignment = [.leading, .center, .trailing][index]
                    label(clock.label(for: layout[position]), position: position)
                        .frame(maxWidth: .infinity, alignment: alignment)
                }
            }
            .font(.caption.monospacedDigit())
            .lineLimit(2)
            .minimumScaleFactor(0.75)
        }
    }

    private func label(_ value: VideoPlaybackTimeClock.Label?, position: VideoPlaybackTimeLayout.Position) -> some View {
        Group {
            switch value {
            case .text(let time): Text(verbatim: time)
            case .endsAt(let time): Text("Ends at \(time)")
            case nil: Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("playback.videoTimeline.\(position.rawValue)")
    }

    private func edit(_ active: Bool) {
        guard active != isEditing else { return }
        isEditing = active
        onInteraction(.drag(active))
        if active {
            if let scrubActions, let id = scrubActions.begin() { activeScrub = (id, scrubActions) }
        } else {
            clearStoryboard()
            if target == nil { cancelScrub() }
            else { seekToTarget() }
        }
    }

    private func clearStoryboard() {
        clearCompactStoryboard()
        if fullStoryboard?.wrappedValue != nil { fullStoryboard?.wrappedValue = nil }
    }

    private func clearCompactStoryboard() {
        storyboardFrame = nil
        if compactStoryboard?.wrappedValue != nil { compactStoryboard?.wrappedValue = nil }
    }

    private func cancelScrub() {
        if let activeScrub { activeScrub.actions.cancel(activeScrub.id) }
        activeScrub = nil
    }

    private func updateTarget(_ position: Double) {
        target = position
        if !isEditing { seekToTarget() }
    }

    private func seekToTarget() {
        guard let target, !isSeeking else { return }
        isSeeking = true
        onInteraction(.controls)
        let scrub = activeScrub
        activeScrub = nil
        Task {
            if let scrub { await scrub.actions.seek(scrub.id, target) }
            else { await seek(target) }
            self.target = nil
            isSeeking = false
        }
    }
}

private struct VideoTimelineStoryboardStrip: View {
    private struct Request: Hashable {
        let center: VideoTimelineStoryboardRequest
        let positions: [Double]
    }

    let request: VideoTimelineStoryboardRequest
    let slots: [VideoTimelineStoryboardStripSlot]
    let source: VideoTimelineStoryboardSource
    @State private var loaded: (request: Request, images: [Double: CGImage])?

    var body: some View {
        let neighbors = slots.filter { $0.index != 0 }
        let pending = Request(center: request, positions: neighbors.compactMap(\.position))
        ZStack {
            if let loaded, loaded.request == pending {
                ForEach(neighbors) { slot in
                    if let position = slot.position, let image = loaded.images[position] {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .frame(width: slot.frame.width, height: slot.frame.height)
                            .clipShape(.rect(cornerRadius: 8))
                            .position(x: VideoTimelineStoryboardGeometry.stripOverflow + slot.frame.midX,
                                      y: slot.frame.height / 2)
                    }
                }
            }
        }
        .task(id: pending) {
            loaded = nil
            guard !pending.positions.isEmpty else { return }
            let images = await source.filmstrip(pending.positions)
            guard !Task.isCancelled else { return }
            loaded = (pending, images)
        }
        .accessibilityHidden(true)
    }
}

struct VideoPlaybackTimeSettingsView: View {
    let accountID: String
    let canEdit: () -> Bool
    var supportsStoryboardPreviews = false
    var supportsJellyfinStoryboardPreviews = false
    var supportsPlexSeekPreview = false
    var moonbaseSync: VideoPlaybackTimeSyncView? = nil
    @AppStorage(VideoPlaybackTimePreferences.storageKey) private var data = Data()

    var body: some View {
        let showTimeline = selection(\.isEnabled)
        Form {
            Section {
                Toggle("Show Video Timeline", isOn: showTimeline)
                    .accessibilityIdentifier("settings.videoTimeline.enabled")
                if supportsStoryboardPreviews && showTimeline.wrappedValue {
                    storyboardControls
                } else if supportsJellyfinStoryboardPreviews && showTimeline.wrappedValue {
                    jellyfinStoryboardControls
                } else if supportsPlexSeekPreview && showTimeline.wrappedValue {
                    plexStoryboardControls
                }
            } footer: {
                Text("Adds a second progress bar with your chosen time labels to the standard iPhone and iPad video player.")
            }
            Section("Above the progress bar") {
                pickers(VideoPlaybackTimeLayout.Position.above)
            }
            Section("Below the progress bar") {
                pickers(VideoPlaybackTimeLayout.Position.below)
            }
            if let moonbaseSync {
                Section {
                    NavigationLink {
                        moonbaseSync
                    } label: {
                        Label("Video Timeline Sync", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .accessibilityIdentifier("settings.videoTimeline.sync")
                }
            }
        }
        .disabled(!canEdit())
        .navigationTitle("Video Timeline")
    }

    private var jellyfinStoryboardControls: some View {
        let mode = selection(\.storyboard.mode)
        let enabled = Binding(get: { mode.wrappedValue.showsPreview },
                              set: { mode.wrappedValue = $0 ? .single : .disabled })
        return Group {
            Toggle("Trick Play", isOn: enabled)
                .accessibilityIdentifier("settings.videoTimeline.storyboard.enabled")
            if enabled.wrappedValue {
                Picker("Layout", selection: mode) {
                    ForEach([VideoTimelineStoryboardMode.single, .strip, .full]) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityValue(Text(mode.wrappedValue.title))
                .accessibilityIdentifier("settings.videoTimeline.storyboard.layout")
                if mode.wrappedValue.showsCompactOptions {
                    compactStoryboardControls
                }
                Toggle("Pause While Scrubbing", isOn: selection(\.pauseWhileScrubbing))
                    .accessibilityIdentifier("settings.videoTimeline.pauseWhileScrubbing")
            }
        }
    }

    private var plexStoryboardControls: some View {
        let enabled = selection(\.plexSeekPreview)
        let mode = selection(\.storyboard.mode)
        return Group {
            Toggle("Trick Play", isOn: enabled)
                .accessibilityIdentifier("settings.videoTimeline.plexSeekPreview")
            if enabled.wrappedValue {
                Picker("Layout", selection: mode) {
                    ForEach([VideoTimelineStoryboardMode.single, .strip, .full]) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityValue(Text(mode.wrappedValue.title))
                .accessibilityIdentifier("settings.videoTimeline.plexPreviewStyle")
                if mode.wrappedValue.showsCompactOptions {
                    compactStoryboardControls
                }
                Toggle("Pause While Scrubbing", isOn: selection(\.pauseWhileScrubbing))
                    .accessibilityIdentifier("settings.videoTimeline.pauseWhileScrubbing")
            }
        }
    }

    private var storyboardControls: some View {
        let mode = selection(\.storyboard.mode)
        return Group {
            Picker("Trick Play", selection: mode) {
                ForEach(VideoTimelineStoryboardMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .accessibilityValue(Text(mode.wrappedValue.title))
            .accessibilityIdentifier("settings.videoTimeline.storyboard.mode")
            if mode.wrappedValue.showsPreview {
                Toggle("Pause While Scrubbing", isOn: selection(\.pauseWhileScrubbing))
                    .accessibilityIdentifier("settings.videoTimeline.pauseWhileScrubbing")
            }
            if mode.wrappedValue.showsCompactOptions {
                compactStoryboardControls
            }
        }
    }

    private var storyboardSize: some View {
        storyboardPercentage(LocalizedStringResource("Preview Size"), value: selection(\.storyboard.sizePercent),
                             range: VideoTimelineStoryboardPreferences.sizeRange,
                             identifier: "settings.videoTimeline.storyboard.size")
    }

    private var compactStoryboardControls: some View {
        Group {
            storyboardSize
            storyboardPercentage(LocalizedStringResource("Distance From Seekbar"), value: selection(\.storyboard.distancePercent),
                                 range: VideoTimelineStoryboardPreferences.distanceRange,
                                 identifier: "settings.videoTimeline.storyboard.distance")
            Toggle("Follow Scrub Position", isOn: selection(\.storyboard.followsPosition))
                .accessibilityIdentifier("settings.videoTimeline.storyboard.follow")
        }
    }

    private func storyboardPercentage(_ title: LocalizedStringResource, value: Binding<Int>,
                                     range: ClosedRange<Int>, identifier: String) -> some View {
        let percentage = Text(Double(value.wrappedValue) / 100, format: .percent.precision(.fractionLength(0)))
        let sliderValue = Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) })
        return VStack(alignment: .leading, spacing: 6) {
            LabeledContent {
                percentage.monospacedDigit()
            } label: {
                Text(title)
            }
            .accessibilityHidden(true)
            Slider(value: sliderValue, in: Double(range.lowerBound)...Double(range.upperBound), step: 5)
                .accessibilityLabel(Text(title))
                .accessibilityValue(percentage)
                .accessibilityIdentifier(identifier)
        }
    }

    private func pickers(_ positions: [VideoPlaybackTimeLayout.Position]) -> some View {
        ForEach(positions) { position in
            Picker(position.title, selection: selection(\.[position])) {
                ForEach(VideoPlaybackTimeSlot.allCases) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("settings.videoTimeline.\(position.rawValue)")
        }
    }

    private func selection<Value>(_ property: WritableKeyPath<VideoPlaybackTimeLayout, Value>) -> Binding<Value> {
        Binding {
            VideoPlaybackTimePreferences(data: data).layout(for: accountID)[keyPath: property]
        } set: { value in
            guard canEdit() else { return }
            var preferences = VideoPlaybackTimePreferences(data: data)
            var layout = preferences.layout(for: accountID)
            layout[keyPath: property] = value
            preferences.set(layout, for: accountID)
            data = preferences.data
        }
    }
}
#endif
