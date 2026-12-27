import AVFoundation
import SwiftUI

struct FeaturedMediaBarRotationAvailability {
    var visible: Bool
    var browsingHome: Bool
    var foreground: Bool
    var interactionPaused: Bool
    var reduceMotion: Bool
    var assistiveNavigation: Bool

    var allowsAutomaticAdvance: Bool {
        visible && browsingHome && foreground && !interactionPaused && !reduceMotion && !assistiveNavigation
    }
}

struct NativeHomeMediaBar: View {
    private enum Control: Hashable { case artwork, previous, next, rotation }

    private struct RotationRequest: Equatable {
        let current: String
        let next: String
        let mode: NativeMediaBarMode
        let interval: NativeMediaBarRotation.Interval
    }

    let catalog: CatalogModel
    let titles: [NativeMediaBarSlide]
    let mode: NativeMediaBarMode
    let height: CGFloat
    let inset: CGFloat
    let options: NativeMediaBarRotation
    let previewOptions: NativeMediaBarPreviewPreferences
    let releaseBadges: [String: NativeMediaBarReleaseBadge]
    let ratingOptions: NativeMediaBarRatingPreferences
    let ratingScores: [MediaBarMDBListClient.Title: MediaBarMDBListClient.Scores]
    let browsingHome: Bool
    let open: (NativeMediaBarSlide) -> Void
    let play: ((NativeMediaBarSlide) -> Void)?
    @Binding var selection: FeaturedMediaBarSelection

    @AppStorage(CaptionAppearance.storageKey) private var captionAppearance = Data()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.catalogIsAtRoot) private var atCatalogRoot
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @FocusState private var focusedControl: Control?
    @State private var visible = false
    @State private var railFocused = false
    @State private var manuallyPaused = false
    @State private var preview = NativeMediaBarPreviewPlayback()
    #if os(iOS)
    @GestureState private var swiping = false
    @State private var lastArtworkSwipe: ContinuousClock.Instant?
    #endif

    private var assistiveNavigation: Bool { voiceOver || switchControl }
    private var interactionPaused: Bool {
        let controlsInUse = manuallyPaused || focusedControl != nil || railFocused
        #if os(iOS)
        return controlsInUse || swiping
        #else
        return controlsInUse
        #endif
    }

    private var previewSelection: NativeMediaBarPreviewPlayback.Selection? {
        #if os(iOS)
        let mobile = true
        let pausesPreview = manuallyPaused || swiping
        #else
        let mobile = false
        let pausesPreview = manuallyPaused
        #endif
        let availability = NativeMediaBarPreviewPolicy(visible: visible, browsingHome: browsingHome && atCatalogRoot,
            foreground: scenePhase == .active, interactionPaused: pausesPreview,
            reduceMotion: reduceMotion, assistiveNavigation: assistiveNavigation)
        guard previewOptions.enabled, NativeMediaBarPreviewPolicy.supports(mode, mobile: mobile),
              availability.allowsPreview, let session = catalog.server?.session,
              let id = selection.active(in: titles)?.localItem?.id else { return nil }
        return NativeMediaBarPreviewPlayback.Selection(session: session, titleID: id, mode: mode,
                                                       options: previewOptions)
    }

    private var previewPlayer: AVPlayer? {
        guard let previewSelection, preview.playing == previewSelection else { return nil }
        return preview.player
    }

    private var automaticRotation: RotationRequest? {
        let availability = FeaturedMediaBarRotationAvailability(
            visible: visible, browsingHome: browsingHome && atCatalogRoot, foreground: scenePhase == .active,
            interactionPaused: interactionPaused, reduceMotion: reduceMotion, assistiveNavigation: assistiveNavigation
        )
        guard options.autoAdvance, availability.allowsAutomaticAdvance, preview.opening == nil, preview.playing == nil,
              let current = selection.active(in: titles),
              let target = selection.target(.automatic, in: titles, mode: mode) else { return nil }
        return RotationRequest(current: current.id, next: target.id, mode: mode, interval: options.interval)
    }

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if mode.supportsMultipleTitles {
                    NativeFeaturedMediaBar(catalog: catalog, titles: titles, mode: mode, height: height, inset: inset,
                                           open: showDetails, selection: $selection, onFocusChanged: { railFocused = $0 },
                                           playbackAction: playbackAction,
                                           previewPlayer: previewPlayer, releaseBadges: releaseBadges, ratingOptions: ratingOptions,
                                           ratingScores: ratingScores)
                } else if let active = selection.active(in: titles) {
                    artwork(active)
                }
            }
            .overlay(alignment: mode == .aya ? .bottom : .top) {
                if previewPlayer != nil, let caption = preview.caption {
                    NativeCaptionText(text: caption, appearance: CaptionAppearance(data: captionAppearance))
                        .padding(12)
                        .accessibilityIdentifier("home.mediaBar.preview.caption")
                        .allowsHitTesting(false)
                }
            }
            #if os(iOS)
            if NativeMediaBarActivation.showsVisibleActions(mode), let active = selection.active(in: titles) {
                visibleActions(for: active)
            }
            #endif
            if titles.count > 1, let index = selection.activeIndex(in: titles) {
                controls(index: index)
            }
        }
        .onScrollVisibilityChange(threshold: 0.5) { visible = $0 }
        .onDisappear {
            visible = false
            preview.stop()
        }
        .onChange(of: previewSelection) { _, selected in preview.stop(unless: selected) }
        .task(id: previewSelection) {
            guard let selected = previewSelection, let title = selection.active(in: titles)?.localItem else { return }
            let finished = await preview.show(selected, title: title, catalog: catalog)
            guard finished, !Task.isCancelled, previewSelection == selected, automaticRotation != nil else { return }
            move(.automatic)
        }
        .task(id: automaticRotation) {
            guard let request = automaticRotation else { return }
            do { try await Task.sleep(for: .seconds(request.interval.rawValue)) }
            catch { return }
            guard !Task.isCancelled, request == automaticRotation else { return }
            move(.automatic)
        }
    }

    private func artwork(_ item: NativeMediaBarSlide) -> some View {
        let additional = MediaBarMDBListClient.Title(item).flatMap { ratingScores[$0] } ?? [:]
        let ratings = NativeMediaBarRatingPresentation(slide: item, mode: mode, options: ratingOptions, additional: additional)
        return Button {
            #if os(iOS)
            // The artwork button can receive its release alongside the drag.
            guard !swiping else { return }
            if let lastArtworkSwipe,
               lastArtworkSwipe.duration(to: ContinuousClock().now) < .milliseconds(300) { return }
            #endif
            showDetails(item)
        } label: {
            NativeMediaBarCard(catalog: catalog, item: item, mode: mode, height: height, inset: inset,
                               previewPlayer: previewPlayer, releaseBadge: releaseBadges[item.id], ratings: ratings)
        }
        #if os(tvOS)
        .buttonStyle(.card)
        .onMoveCommand(perform: (mode == .banner || mode == .aya) && titles.count > 1 ? moveArtwork : nil)
        #else
        .buttonStyle(.plain)
        .simultaneousGesture(sidewaysSwipe, including: titles.count > 1 ? .all : .none)
        #endif
        .focused($focusedControl, equals: .artwork)
        .accessibilityLabel(item.name)
        .accessibilityValue(nativeMediaBarAccessibilityValue(release: releaseBadges[item.id], ratings: ratings,
                                                             playingTrailer: previewPlayer != nil, locale: locale))
        .accessibilityHint("Opens details")
        .accessibilityIdentifier("catalog.featured")
        .featuredPlaybackAction(playbackAction(for: item))
        .padding(.horizontal, inset)
    }

    private func showDetails(_ item: NativeMediaBarSlide) {
        preview.stop()
        open(item)
    }

    private func playbackAction(for item: NativeMediaBarSlide) -> (() -> Void)? {
        guard let play, NativeMediaBarActivation.playableItem(from: item, policy: kidsModePolicy) != nil else { return nil }
        return {
            guard browsingHome, atCatalogRoot else { return }
            preview.stop()
            play(item)
        }
    }

    #if os(iOS)
    private func visibleActions(for item: NativeMediaBarSlide) -> some View {
        HStack {
            if let play = playbackAction(for: item) {
                Button("Play", systemImage: "play.fill", action: play)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("home.mediaBar.play")
            }
            Button("Details", systemImage: "info.circle") { showDetails(item) }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("home.mediaBar.details")
        }
        .padding(.horizontal, inset)
    }
    #endif

    private func controls(index: Int) -> some View {
        HStack(spacing: 10) {
            Button { move(.previous) } label: {
                Image(systemName: "chevron.backward").frame(minWidth: 44, minHeight: 44)
            }
            .focused($focusedControl, equals: .previous)
            .disabled(selection.target(.previous, in: titles, mode: mode) == nil)
            .accessibilityLabel("Previous Featured Title")
            .accessibilityIdentifier("home.mediaBar.previous")

            Text("\(index + 1) of \(titles.count)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("home.mediaBar.position")

            Button { move(.next) } label: {
                Image(systemName: "chevron.forward").frame(minWidth: 44, minHeight: 44)
            }
            .focused($focusedControl, equals: .next)
            .accessibilityLabel("Next Featured Title")
            .accessibilityIdentifier("home.mediaBar.next")

            if options.autoAdvance && !reduceMotion && !assistiveNavigation {
                Button { manuallyPaused.toggle() } label: {
                    Image(systemName: manuallyPaused ? "play.fill" : "pause.fill").frame(minWidth: 44, minHeight: 44)
                }
                .focused($focusedControl, equals: .rotation)
                .accessibilityLabel(manuallyPaused ? "Resume Featured Titles" : "Pause Featured Titles")
                .accessibilityIdentifier("home.mediaBar.pause")
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, inset)
    }

    private func move(_ movement: FeaturedMediaBarSelection.Movement) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            _ = selection.move(movement, in: titles, mode: mode)
        }
    }

    #if os(tvOS)
    private func moveArtwork(_ direction: MoveCommandDirection) {
        switch direction {
        case .left: move(layoutDirection == .rightToLeft ? .next : .previous)
        case .right: move(layoutDirection == .rightToLeft ? .previous : .next)
        default: break
        }
    }
    #endif

    #if os(iOS)
    private var sidewaysSwipe: some Gesture {
        DragGesture(minimumDistance: 24)
            .updating($swiping) { drag, active, _ in
                active = isSideways(drag.translation)
            }
            .onChanged { drag in
                if isSideways(drag.translation) { lastArtworkSwipe = ContinuousClock().now }
            }
            .onEnded { drag in
                guard isSideways(drag.translation) else { return }
                lastArtworkSwipe = ContinuousClock().now
                let movesForward = layoutDirection == .leftToRight
                    ? drag.translation.width < 0 : drag.translation.width > 0
                move(movesForward ? .next : .previous)
            }
    }

    private func isSideways(_ translation: CGSize) -> Bool {
        abs(translation.width) > max(32, abs(translation.height) * 1.2)
    }
    #endif
}
