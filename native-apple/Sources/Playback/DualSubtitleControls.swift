import SwiftUI

struct NativeSubtitleMenu: View {
    let session: NativePlayerSession
    @State private var showsSecondarySettings = false

    var body: some View {
        Menu {
            Picker("External Subtitles", selection: Binding(
                get: { session.selectedExternalSubtitle },
                set: session.selectExternalSubtitle
            )) {
                Text("Off").tag(nil as Int?)
                ForEach(session.externalSubtitleTracks) { track in Text(track.title).tag(Optional(track.id)) }
            }
            if !session.secondarySubtitleTracks.isEmpty {
                Menu("Secondary Subtitle", systemImage: "text.line.2.alt") {
                    Picker("Secondary Subtitle", selection: Binding(
                        get: { session.selectedSecondaryExternalSubtitle },
                        set: session.selectSecondaryExternalSubtitle
                    )) {
                        Text("Off").tag(nil as Int?)
                        ForEach(session.secondarySubtitleTracks) { track in Text(track.title).tag(Optional(track.id)) }
                    }
                    Button("Secondary Subtitle Settings", systemImage: "slider.horizontal.3") {
                        showsSecondarySettings = true
                    }
                }
                .accessibilityIdentifier("playback.secondarySubtitle")
            }
        } label: {
            Label("External Subtitles", systemImage: "captions.bubble")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .accessibilityIdentifier("playback.externalSubtitles")
        .sheet(isPresented: $showsSecondarySettings) {
            SecondarySubtitleSettingsView(session: session)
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
