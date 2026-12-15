import SwiftUI

struct NativeAudioTrackMenu: View {
    let session: NativePlayerSession
    var onInteraction: () -> Void = {}

    var body: some View {
        Menu {
            if session.cappedPlexAudioChoices.isEmpty {
                Picker("Audio Track", selection: Binding(
                    get: { session.selectedAudioTrack },
                    set: { id in
                        guard let id else { return }
                        onInteraction()
                        session.selectAudioTrack(id)
                    }
                )) {
                    ForEach(session.audioTracks) { track in Text(track.title).tag(Optional(track.id)) }
                }
                .pickerStyle(.inline)
            } else {
                Picker("Audio Track", selection: Binding(
                    get: { session.selectedCappedPlexAudio },
                    set: { id in
                        guard let id else { return }
                        onInteraction()
                        Task { await session.switchCappedPlexAudio(id) }
                    }
                )) {
                    ForEach(session.cappedPlexAudioChoices) { track in Text(track.title).tag(Optional(track.id)) }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label("Audio Track", systemImage: "waveform")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .accessibilityValue(Text(selectedTitle ?? String(localized: "Automatic")))
        .accessibilityIdentifier("playback.audioTracks")
        .disabled(session.isSwitchingCappedPlexAudio)
    }

    private var selectedTitle: String? {
        session.cappedPlexAudioChoices.first { $0.id == session.selectedCappedPlexAudio }?.title
            ?? session.audioTracks.first { $0.id == session.selectedAudioTrack }?.title
    }
}

struct NativeSubtitleMenu: View {
    private enum Primary: Hashable {
        case off
        case embedded(NativeMediaTrack.ID)
        case external(Int)
        case rendered(Int)
    }

    let session: NativePlayerSession
    var download: (() -> Void)? = nil
    var adjustPrimaryDelay: (() -> Void)? = nil
    var onInteraction: () -> Void = {}
    @State private var showsSecondarySettings = false

    var body: some View {
        Menu {
            Picker("Subtitles", selection: Binding(get: { primary }, set: selectPrimary)) {
                if session.canTurnSubtitlesOff || session.selectedBurnedSubtitleID != nil { Text("Off").tag(Primary.off) }
                if session.selectedBurnedSubtitleID == nil {
                    ForEach(session.embeddedSubtitleTracks) { track in
                        Text(track.title).tag(Primary.embedded(track.id))
                    }
                }
                if !session.burnedSubtitleTracks.isEmpty {
                    Section("Server-Rendered Subtitles") {
                        ForEach(session.burnedSubtitleTracks) { track in
                            Text(track.title).tag(Primary.rendered(track.id))
                        }
                    }
                }
                if !session.externalSubtitleTracks.isEmpty {
                    Section("External Subtitles") {
                        ForEach(session.externalSubtitleTracks) { track in
                            Text(track.title).tag(Primary.external(track.id))
                        }
                    }
                }
            }
            .pickerStyle(.inline)
            if !session.secondarySubtitleTracks.isEmpty {
                Menu("Secondary Subtitle", systemImage: "text.line.2.alt") {
                    Picker("Secondary Subtitle", selection: Binding(
                        get: { session.selectedSecondaryExternalSubtitle },
                        set: { id in
                            onInteraction()
                            session.selectSecondaryExternalSubtitle(id)
                        }
                    )) {
                        Text("Off").tag(nil as Int?)
                        ForEach(session.secondarySubtitleTracks) { track in Text(track.title).tag(Optional(track.id)) }
                    }
                    Button("Secondary Subtitle Settings", systemImage: "slider.horizontal.3") {
                        onInteraction()
                        showsSecondarySettings = true
                    }
                }
                .accessibilityIdentifier("playback.secondarySubtitle")
            }
            if session.offersPrimarySubtitleDelay, let adjustPrimaryDelay {
                Button("Subtitle Delay", systemImage: "timer", action: adjustPrimaryDelay)
                    .accessibilityIdentifier("playback.primarySubtitleDelay.open")
            }
            if let download {
                Button("Download Subtitles", systemImage: "arrow.down.circle", action: download)
                    .accessibilityIdentifier("playback.subtitles.download")
            }
        } label: {
            Label("Subtitles", systemImage: "captions.bubble")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .accessibilityValue(Text(primaryTitle))
        .accessibilityIdentifier("playback.externalSubtitles")
        .disabled(session.isSwitchingBurnedSubtitle)
        .sheet(isPresented: $showsSecondarySettings, onDismiss: onInteraction) {
            SecondarySubtitleSettingsView(session: session)
        }
    }

    private var primary: Primary {
        if let id = session.selectedBurnedSubtitleID { return .rendered(id) }
        if let id = session.selectedExternalSubtitle { return .external(id) }
        if let id = session.selectedEmbeddedSubtitle { return .embedded(id) }
        return .off
    }

    private var primaryTitle: String {
        switch primary {
        case .off: String(localized: "Off")
        case .embedded(let id): session.embeddedSubtitleTracks.first { $0.id == id }?.title ?? ""
        case .external(let id): session.externalSubtitleTracks.first { $0.id == id }?.title ?? ""
        case .rendered(let id): session.burnedSubtitleTracks.first { $0.id == id }?.title ?? ""
        }
    }

    private func selectPrimary(_ choice: Primary) {
        onInteraction()
        switch choice {
        case .off:
            if session.selectedBurnedSubtitleID != nil { switchRenderedSubtitle(nil) }
            else { session.selectEmbeddedSubtitle(nil) }
        case .embedded(let id): session.selectEmbeddedSubtitle(id)
        case .external(let id):
            if session.selectedBurnedSubtitleID != nil { switchRenderedSubtitle(nil, then: id) }
            else { session.selectExternalSubtitle(id, explicitly: true) }
        case .rendered(let id): switchRenderedSubtitle(id)
        }
    }

    private func switchRenderedSubtitle(_ id: Int?, then externalID: Int? = nil) {
        Task {
            do {
                try await session.switchBurnedSubtitle(id)
                if let externalID { session.selectExternalSubtitle(externalID) }
            } catch is CancellationError {
                return
            } catch {
                session.subtitleError = (error as? PlaybackFailure)?.message ?? "The selected subtitle could not be loaded."
            }
        }
    }
}

struct NativeSubtitleOverlay: View {
    let session: NativePlayerSession
    let primaryAppearance: CaptionAppearance
    @AppStorage(SecondarySubtitleAppearance.storageKey) private var stored = Data()

    var body: some View {
        if session.subtitleText != nil || session.secondarySubtitleText != nil {
            let appearance = SecondarySubtitleAppearance(data: stored)
            GeometryReader { geometry in
                if let secondary = session.secondarySubtitleText, session.selectedExternalSubtitle == nil {
                    // Leave room for an AVKit caption whose placement is managed by the system.
                    secondaryText(secondary, appearance: appearance)
                        .padding(.top, 68 + geometry.size.height * appearance.renderedSeparation)
                        .padding(.horizontal)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else {
                    VStack(spacing: appearance.spacing(forHeight: geometry.size.height)) {
                        if let secondary = session.secondarySubtitleText {
                            secondaryText(secondary, appearance: appearance)
                        }
                        if let primary = session.subtitleText {
                            NativeCaptionText(text: primary, appearance: primaryAppearance)
                                .accessibilityIdentifier("playback.subtitleText")
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 44 + geometry.size.height * primaryAppearance.renderedOffset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func secondaryText(_ cue: String, appearance: SecondarySubtitleAppearance) -> some View {
        NativeCaptionText(text: cue, appearance: appearance.style(basedOn: primaryAppearance))
            .accessibilityIdentifier("playback.secondarySubtitleText")
    }
}

private struct SecondarySubtitleSettingsView: View {
    let session: NativePlayerSession
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SecondarySubtitleAppearance.storageKey) private var stored = Data()

    var body: some View {
        NavigationStack {
            Form {
                Section("Timing") {
                    #if os(tvOS)
                    Button("Show Earlier", systemImage: "minus") { adjustDelay(by: -100) }
                        .disabled(delayMilliseconds <= -5_000)
                    LabeledContent("Delay", value: delayLabel)
                    Button("Show Later", systemImage: "plus") { adjustDelay(by: 100) }
                        .disabled(delayMilliseconds >= 5_000)
                    #else
                    Stepper(onIncrement: { adjustDelay(by: 100) }, onDecrement: { adjustDelay(by: -100) }) {
                        LabeledContent("Delay", value: delayLabel)
                    }
                    #endif
                    if delayMilliseconds != 0 {
                        Button("Reset Delay") { session.setSecondarySubtitleDelay(0) }
                    }
                }
                Section("Appearance") {
                    Picker("Text Color", selection: setting(\.foreground)) {
                        Text("Match Primary").tag(nil as CaptionAppearance.Foreground?)
                        ForEach(CaptionAppearance.Foreground.allCases) { foreground in
                            Label(foreground.rawValue.capitalized, systemImage: "circle.fill").tag(Optional(foreground))
                        }
                    }
                    Picker("Text Size", selection: setting(\.textSize)) {
                        Text("Match Primary").tag(nil as Double?)
                        ForEach([14.0, 17, 20, 23, 26, 32, 40, 48], id: \.self) { size in
                            Text(size.formatted()).tag(Optional(size))
                        }
                    }
                    Picker("Vertical Offset", selection: setting(\.separation)) {
                        Text("Default").tag(0.0)
                        ForEach([0.02, 0.04, 0.06], id: \.self) { offset in
                            Text("+" + offset.formatted(.percent)).tag(offset)
                        }
                    }
                    Button("Restore Appearance Defaults") { stored = SecondarySubtitleAppearance().data }
                }
            }
            .navigationTitle("Secondary Subtitle")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private var delayMilliseconds: Int { Int((session.secondarySubtitleDelay * 1_000).rounded()) }

    private var delayLabel: String {
        let value = delayMilliseconds
        return (value > 0 ? "+" : "") + "\(value) ms"
    }

    private func adjustDelay(by milliseconds: Int) {
        session.setSecondarySubtitleDelay(Double(delayMilliseconds + milliseconds) / 1_000)
    }

    private func setting<Value>(_ key: WritableKeyPath<SecondarySubtitleAppearance, Value>) -> Binding<Value> {
        Binding(get: { SecondarySubtitleAppearance(data: stored)[keyPath: key] }, set: { new in
            var appearance = SecondarySubtitleAppearance(data: stored)
            appearance[keyPath: key] = new
            stored = appearance.data
        })
    }
}
