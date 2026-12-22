import SwiftUI

struct PlaybackNavigationView: View {
    @Environment(\.dismiss) private var dismiss
    let session: NativePlayerSession
    private let seeksBackwardOnSelect: Bool
    private let insideNavigationStack: Bool
    private var playbackSkips = PlaybackSkipPreferences()
    @State private var position: Double
    @State private var cachedImage: (ImageKey, CGImage)?
    @State private var isJumping = false

    private enum ImageKey: Hashable {
        case remote(PlaybackPreviewImage)
        case local(Double)
    }

    init(session: NativePlayerSession, seeksBackwardOnSelect: Bool = false, insideNavigationStack: Bool = false) {
        self.session = session
        self.seeksBackwardOnSelect = seeksBackwardOnSelect
        self.insideNavigationStack = insideNavigationStack
        let duration = session.navigationDuration ?? session.navigationPosition
        _position = State(initialValue: min(session.navigationPosition, duration))
    }

    var body: some View {
        let navigation = Group {
            List {
                if let duration = session.navigationDuration {
                    Section {
                        if let imageKey { previewImage(for: imageKey) }
                        HStack {
                            Text(Duration.seconds(position), format: .time(pattern: .hourMinuteSecond))
                                .accessibilityIdentifier("playback.timeline.elapsed")
                                .monospacedDigit()
                            Spacer()
                            Text(Duration.seconds(duration), format: .time(pattern: .hourMinuteSecond))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        #if os(iOS)
                        Slider(value: $position, in: 0...duration) { Text("Playback Position") }
                            .accessibilityValue(Duration.seconds(position).formatted(.time(pattern: .hourMinuteSecond)))
                        #endif
                        if seeksBackwardOnSelect {
                            skipBackwardButton
                            if preview != nil {
                                Button("Preview Earlier", systemImage: "backward.frame", action: previewEarlier)
                                    .accessibilityIdentifier("playback.timeline.previewEarlier")
                            }
                        }
                        HStack {
                            if !seeksBackwardOnSelect { skipBackwardButton }
                            Button(playbackSkips.forward.title(for: .forward), systemImage: playbackSkips.forward.symbol(for: .forward)) {
                                position = min(duration, position + playbackSkips.offset(for: .forward))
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
                                jump(to: chapter.start)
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
            .task(id: imageKey) {
                guard let imageKey, cachedImage?.0 != imageKey else { return }
                // Dragging over the same sprite sheet only crops the cached image.
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                let image = await loadImage(for: imageKey)
                guard !Task.isCancelled, let image else { return }
                cachedImage = (imageKey, image)
            }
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
                seekAndDismiss { await session.seekRelative(by: offset) }
            } else {
                previewEarlier()
            }
        }
        .accessibilityIdentifier("playback.timeline.skipBack")
    }

    private func previewEarlier() {
        position = max(0, position + playbackSkips.offset(for: .backward))
    }

    private var preview: PlaybackPreview? { session.navigation.preview(at: position) }

    private var imageKey: ImageKey? {
        if let preview { return .remote(preview.image) }
        guard session.offersLocalPreviews else { return nil }
        return .local(position.rounded(.down))
    }

    @ViewBuilder
    private func previewImage(for key: ImageKey) -> some View {
        if let (cachedKey, image) = cachedImage, cachedKey == key, let result = crop(image) {
            Image(result, scale: 1, label: Text("Seek Preview"))
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 180)
                .accessibilityIdentifier("playback.timeline.preview")
        } else {
            Color.secondary.opacity(0.12)
                .frame(height: 130)
                .accessibilityHidden(true)
        }
    }

    private func crop(_ image: CGImage) -> CGImage? {
        guard let crop = preview?.sourceRect else { return image }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard bounds.contains(crop) else { return nil }
        return image.cropping(to: crop)
    }

    private func loadImage(for key: ImageKey) async -> CGImage? {
        switch key {
        case .remote(let image): await session.navigationPreview(for: image)
        case .local(let position): await session.localNavigationPreview(at: position)
        }
    }

    private func jump(to position: Double) {
        seekAndDismiss { await session.seekFromNavigation(to: position) }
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
