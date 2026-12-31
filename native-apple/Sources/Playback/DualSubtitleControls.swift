import AVFoundation
import SwiftUI

struct NativeAudioTrackMenu: View {
    let session: NativePlayerSession
    var onInteraction: () -> Void = {}
    var onAudioChoice: ((NativeMediaTrack.ID) -> Void)?
    var jellyfinHLSAudio: JellyfinHLSAudioMenu?

    var body: some View {
        Menu {
            if let jellyfinHLSAudio, let item = session.player.currentItem {
                Picker("Audio Track", selection: Binding(
                    get: { jellyfinHLSAudio.selected },
                    set: { id in
                        onInteraction()
                        Task { await session.selectJellyfinHLSAudio(id, on: item) }
                    }
                )) {
                    ForEach(jellyfinHLSAudio.tracks) { track in
                        Text(jellyfinHLSAudio.title(for: track)).tag(track.id)
                    }
                }
                .pickerStyle(.inline)
            } else if session.cappedPlexAudioChoices.isEmpty {
                Picker("Audio Track", selection: Binding(
                    get: { session.selectedAudioTrack },
                    set: { id in
                        guard let id else { return }
                        onInteraction()
                        session.selectAudioTrack(id)
                        onAudioChoice?(id)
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
        if let jellyfinHLSAudio, let track = jellyfinHLSAudio.tracks.first(where: { $0.id == jellyfinHLSAudio.selected }) {
            return jellyfinHLSAudio.title(for: track)
        }
        return session.cappedPlexAudioChoices.first { $0.id == session.selectedCappedPlexAudio }?.title
            ?? session.audioTracks.first { $0.id == session.selectedAudioTrack }?.title
    }
}

struct NativeSubtitleMenu: View {
    let session: NativePlayerSession
    let secondaryTracks: [PlaybackSubtitleTrack]
    var download: (() -> Void)? = nil
    var adjustPrimaryDelay: (() -> Void)? = nil
    var adjustPrimaryAppearance: (() -> Void)? = nil
    var adjustSecondaryDelay: (() -> Void)? = nil
    var secondaryColor: Binding<JellyfinSecondaryCaptionColors.Choice>? = nil
    var secondarySize: Binding<Double>? = nil
    var secondarySpacing: Binding<Double>? = nil
    var onInteraction: () -> Void = {}
    var onPrimarySeriesChoice: ((PrimarySeriesSubtitleAction) -> Void)?
    @State private var showsSecondarySettings = false

    var body: some View {
        Menu {
            primaryPicker.pickerStyle(.inline)
            if !secondaryTracks.isEmpty {
                Menu("Secondary Subtitle", systemImage: "text.line.2.alt") {
                    SecondarySubtitlePicker(session: session, tracks: secondaryTracks, onInteraction: onInteraction)
                    if let adjustSecondaryDelay {
                        Button("Subtitle Delay", systemImage: "timer") {
                            onInteraction()
                            adjustSecondaryDelay()
                        }
                        .accessibilityIdentifier("playback.secondarySubtitleDelay.open")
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
            if let adjustPrimaryAppearance {
                Button("Subtitle Appearance", systemImage: "textformat.size", action: adjustPrimaryAppearance)
                    .accessibilityIdentifier("playback.primarySubtitleAppearance.open")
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
        .accessibilityValue(Text(primaryPicker.selectedTitle))
        .accessibilityIdentifier("playback.externalSubtitles")
        .disabled(session.isSwitchingBurnedSubtitle)
        .sheet(isPresented: $showsSecondarySettings, onDismiss: onInteraction) {
            SecondarySubtitleSettingsPresentation(session: session, adjustDelay: adjustSecondaryDelay,
                                                  color: secondaryColor, size: secondarySize, spacing: secondarySpacing)
        }
    }

    private var primaryPicker: PrimarySubtitlePicker {
        PrimarySubtitlePicker(title: "Subtitles", session: session, onInteraction: onInteraction,
                              onPrimarySeriesChoice: onPrimarySeriesChoice)
    }
}

private struct PrimarySubtitlePicker: View {
    private enum Primary: Hashable {
        case off
        case embedded(NativeMediaTrack.ID)
        case localBitmap(Int)
        case external(Int)
        case rendered(Int)
        case streamedBitmap(Int)
    }

    let title: LocalizedStringKey
    let session: NativePlayerSession
    var onInteraction: () -> Void = {}
    var onPrimarySeriesChoice: ((PrimarySeriesSubtitleAction) -> Void)?

    var body: some View {
        Picker(title, selection: Binding(get: { primary }, set: selectPrimary)) {
            if offersOff {
                Text("Off").tag(Primary.off)
            }
            if session.selectedBurnedSubtitleID == nil {
                ForEach(session.embeddedSubtitleTracks) { track in
                    Text(track.title).tag(Primary.embedded(track.id))
                }
                ForEach(session.localEmbeddedPGSTracks) { track in
                    Text(track.title).tag(Primary.localBitmap(track.id))
                        .accessibilityIdentifier("playback.captions.primary.aether.\(track.id)")
                }
                ForEach(session.streamedJellyfinEmbeddedPGSTracks) { track in
                    Text(track.title).tag(Primary.streamedBitmap(track.id))
                }
            }
            if !session.burnedSubtitleTracks.isEmpty, session.streamedJellyfinEmbeddedPGSTracks.isEmpty {
                Section("Server-Rendered Subtitles") {
                    ForEach(session.burnedSubtitleTracks) { track in
                        Text(track.title).tag(Primary.rendered(track.id))
                    }
                }
            }
            if !session.externalPrimarySubtitleTracks.isEmpty {
                Section("External Subtitles") {
                    ForEach(session.externalPrimarySubtitleTracks) { track in
                        Text(track.title).tag(Primary.external(track.id))
                            .accessibilityIdentifier("playback.captions.primary.external.\(track.id)")
                    }
                }
            }
        }
        .accessibilityIdentifier("playback.captions.primary")
    }

    private var primary: Primary {
        if let id = session.selectedBurnedSubtitleID { return .rendered(id) }
        if let id = session.selectedLocalEmbeddedPGS { return .localBitmap(id) }
        if let id = session.selectedStreamedJellyfinEmbeddedPGS { return .streamedBitmap(id) }
        if let id = session.selectedExternalSubtitle { return .external(id) }
        if let id = session.selectedEmbeddedSubtitle { return .embedded(id) }
        return .off
    }

    private var offersOff: Bool {
        if session.selectedStreamedJellyfinEmbeddedPGS != nil { return true }
        return session.canTurnSubtitlesOff || session.selectedBurnedSubtitleID != nil || session.offersDownloadedSubtitleOff
    }

    var selectedTitle: String {
        switch primary {
        case .off: String(localized: "Off")
        case .embedded(let id): session.embeddedSubtitleTracks.first { $0.id == id }?.title ?? ""
        case .localBitmap(let id): session.localEmbeddedPGSTracks.first { $0.id == id }?.title ?? ""
        case .external(let id): session.externalSubtitleTracks.first { $0.id == id }?.title ?? ""
        case .rendered(let id): session.burnedSubtitleTracks.first { $0.id == id }?.title ?? ""
        case .streamedBitmap(let id): session.streamedJellyfinEmbeddedPGSTracks.first { $0.id == id }?.title ?? ""
        }
    }

    private func selectPrimary(_ choice: Primary) {
        onInteraction()
        switch choice {
        case .off:
            #if os(iOS)
            if session.clearIPhoneStreamedJellyfinEmbeddedPGS() { return }
            #elseif os(tvOS)
            if session.selectedStreamedJellyfinEmbeddedPGS != nil, session.clearTVExternalSubtitle() {
                onPrimarySeriesChoice?(.off)
                return
            }
            #endif
            if session.selectedBurnedSubtitleID != nil {
                switchRenderedSubtitle(nil)
            } else {
                session.turnPrimarySubtitlesOff()
                onPrimarySeriesChoice?(.off)
            }
        case .embedded(let id):
            session.selectEmbeddedSubtitle(id)
            #if os(iOS)
            onPrimarySeriesChoice?(.embedded(id))
            #endif
        case .localBitmap(let id): session.selectExternalSubtitle(id, explicitly: true)
        case .external(let id):
            if session.selectedBurnedSubtitleID != nil {
                switchRenderedSubtitle(nil, then: id)
            } else {
                #if os(iOS)
                session.selectExternalSubtitle(id, explicitly: true) { onPrimarySeriesChoice?(.external(id)) }
                #else
                session.selectExternalSubtitle(id, explicitly: true)
                onPrimarySeriesChoice?(.external(id))
                #endif
            }
        case .rendered(let id): switchRenderedSubtitle(id)
        case .streamedBitmap(let id): session.selectStreamedJellyfinEmbeddedPGS(id)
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

private struct SecondarySubtitlePicker: View {
    private enum Choice: Hashable {
        case off
        case track(Int)
    }

    let session: NativePlayerSession
    let tracks: [PlaybackSubtitleTrack]
    var onInteraction: () -> Void = {}

    var body: some View {
        Picker("Secondary Subtitle", selection: Binding(get: { selected }, set: select)) {
            Text("Off").tag(Choice.off).accessibilityIdentifier("playback.captions.secondary.off")
            ForEach(tracks) { track in
                Text(track.title).tag(Choice.track(track.id))
                    .accessibilityIdentifier("playback.captions.secondary.\(track.id)")
            }
        }
    }

    private var selected: Choice {
        session.selectedSecondaryExternalSubtitle.map(Choice.track) ?? .off
    }

    private func select(_ choice: Choice) {
        onInteraction()
        switch choice {
        case .off: session.selectSecondaryExternalSubtitle(nil, explicitly: true)
        case let .track(id): session.selectSecondaryExternalSubtitle(id, explicitly: true)
        }
    }
}

#if os(iOS)
struct IPhoneSecondarySubtitleSettings: View {
    let accountID: String
    let canEdit: () -> Bool
    @Environment(\.locale) private var locale
    @AppStorage(IPhoneJellyfinSecondarySubtitlePreferences.storageKey) private var stored = Data()

    private var settings: IPhoneJellyfinSecondarySubtitlePreferences.Settings {
        IPhoneJellyfinSecondarySubtitlePreferences(data: stored).settings(for: accountID)
    }

    var body: some View {
        Form {
            Toggle("Secondary Subtitles", isOn: Binding(get: { settings.enabled }, set: { value in
                update { $0.setEnabled(value, for: accountID) }
            }))
            .accessibilityIdentifier("settings.playback.secondarySubtitles.enabled")
            if settings.enabled {
                NavigationLink {
                    List {
                        languageButton("")
                        ForEach(SecondarySubtitleRules.languageOptions(in: locale), id: \.self) { code in
                            languageButton(code)
                        }
                    }
                    .navigationTitle("Preferred Language")
                } label: {
                    LabeledContent {
                        Text(languageName(settings.language))
                    } label: {
                        Text("Preferred Secondary Subtitle Language")
                    }
                    .accessibilityElement(children: .combine)
                }
                .accessibilityIdentifier("settings.playback.secondarySubtitles.language")
            }
        }
        .disabled(!canEdit())
        .navigationTitle("Secondary Subtitles")
    }

    private func languageButton(_ code: String) -> some View {
        let selected = settings.language == code
        return Button {
            update { $0.setLanguage(code, for: accountID) }
        } label: {
            HStack {
                Text(languageName(code))
                Spacer()
                if selected { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings.playback.secondarySubtitles.language.\(code.isEmpty ? "none" : code)")
    }

    private func languageName(_ code: String) -> String {
        code.isEmpty ? String(localized: "None") : (locale.localizedString(forLanguageCode: code) ?? code)
    }

    private func update(_ edit: (inout IPhoneJellyfinSecondarySubtitlePreferences) -> Void) {
        guard canEdit() else { return }
        var preferences = IPhoneJellyfinSecondarySubtitlePreferences(data: stored)
        edit(&preferences)
        stored = preferences.data
    }
}
#endif

#if os(tvOS)
struct TVSecondarySubtitlePreferences: DynamicProperty {
    @AppStorage(SecondarySubtitleRules.enabledPreferenceKey) var isEnabled = false
    @AppStorage(SecondarySubtitleLanguagePreferences.storageKey) private var stored = Data()

    func language(for accountID: String?) -> String {
        SecondarySubtitleLanguagePreferences(data: stored).language(for: accountID)
    }

    func setLanguage(_ language: String, for accountID: String) {
        var preferences = SecondarySubtitleLanguagePreferences(data: stored)
        preferences.setLanguage(language, for: accountID)
        stored = preferences.data
    }

    @MainActor func tracks(for session: NativePlayerSession) -> [PlaybackSubtitleTrack] {
        SecondarySubtitleRules.offeredTracks(session.secondarySubtitleTracks, primary: session.selectedExternalSubtitle,
                                              secondary: session.selectedSecondaryExternalSubtitle, enabled: isEnabled,
                                              preferredLanguage: language(for: session.request.accountID))
    }
}

struct TVSecondarySubtitleSettings: View {
    let accountID: String
    let canEdit: () -> Bool
    @Environment(\.locale) private var locale
    private var preferences = TVSecondarySubtitlePreferences()

    var body: some View {
        Form {
            Toggle("Secondary Subtitles", isOn: preferences.$isEnabled)
                .accessibilityIdentifier("settings.playback.secondarySubtitles.enabled")
            if preferences.isEnabled {
                NavigationLink {
                    List {
                        languageButton("", title: String(localized: "None"))
                        ForEach(SecondarySubtitleRules.languageOptions(in: locale), id: \.self) { code in
                            languageButton(code, title: languageName(code))
                        }
                    }
                    .navigationTitle("Preferred Language")
                } label: {
                    let language = preferences.language(for: accountID)
                    LabeledContent {
                        Text(language.isEmpty ? String(localized: "None") : languageName(language))
                    } label: {
                        Text("Preferred Secondary Subtitle Language")
                    }
                }
                .accessibilityIdentifier("settings.playback.secondarySubtitles.language")
            }
        }
        .disabled(!canEdit())
        .navigationTitle("Secondary Subtitles")
    }

    private func languageButton(_ code: String, title: String) -> some View {
        let selected = preferences.language(for: accountID) == code
        return Button {
            guard canEdit() else { return }
            preferences.setLanguage(code, for: accountID)
        } label: {
            HStack {
                Text(title)
                Spacer()
                if selected { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings.playback.secondarySubtitles.language.\(code.isEmpty ? "none" : code)")
    }

    private func languageName(_ code: String) -> String {
        locale.localizedString(forLanguageCode: code) ?? code
    }
}

struct TVExternalSubtitleControls: View {
    let session: NativePlayerSession
    let downloadTarget: RemoteSubtitleDownloadTarget?
    let initialDownloadLanguage: String
    let primarySize: Binding<Double>?
    let primaryOffset: Binding<Double>?
    let secondaryColor: Binding<JellyfinSecondaryCaptionColors.Choice>?
    let secondarySize: Binding<Double>?
    let secondarySpacing: Binding<Double>?
    let onPositionPreview: (Bool) -> Void
    let isDownloadCurrent: @MainActor (RemoteSubtitleDownloadTarget) -> Bool
    var onPrimarySeriesChoice: ((PrimarySeriesSubtitleAction) -> Void)?
    let onContentFocus: (Bool) -> Void
    @AppStorage(JellyfinSavedSubtitleSearchLanguages.storageKey) private var savedSubtitleSearchLanguages = ""
    @State private var subtitleDownload: RemoteSubtitleDownloadTarget?
    @FocusState private var downloadFocused: Bool
    private var preferences = TVSecondarySubtitlePreferences()

    var body: some View {
        let secondaryTracks = preferences.tracks(for: session)
        NavigationStack {
            Form {
                if session.streamedJellyfinEmbeddedPGSTracks.isEmpty {
                    primaryPicker.pickerStyle(.navigationLink)
                } else {
                    NavigationLink {
                        List { primaryPicker.pickerStyle(.inline) }
                            .navigationTitle("Primary Subtitle")
                    } label: {
                        LabeledContent("Primary Subtitle", value: primaryPicker.selectedTitle)
                    }
                    .accessibilityIdentifier("playback.captions.primary")
                }
                if let trackID = primaryTimingTrackID {
                    NavigationLink {
                        TVPrimarySubtitleTiming(session: session, trackID: trackID,
                                                requiresBitmap: session.hasTVPrimaryBitmapTiming)
                    } label: {
                        Label("Subtitle Delay", systemImage: "timer")
                    }
                    .accessibilityIdentifier("playback.primarySubtitleDelay.open")
                }
                if let track = primaryTextTrack {
                    if let primarySize {
                        NavigationLink {
                            TVPrimarySubtitleSize(session: session, trackID: track.id, size: primarySize)
                        } label: {
                            Label("Subtitle Size", systemImage: "textformat.size")
                        }
                        .accessibilityIdentifier("playback.primarySubtitleSize.open")
                    }
                    if let primaryOffset {
                        NavigationLink {
                            TVPrimarySubtitleOffset(session: session, trackID: track.id, offset: primaryOffset)
                                .onAppear { onPositionPreview(true) }
                                .onDisappear { onPositionPreview(false) }
                        } label: {
                            Label("Vertical Offset", systemImage: "arrow.up.and.down")
                        }
                        .accessibilityIdentifier("playback.primarySubtitleOffset.open")
                    }
                }
                if session.canClearTVExternalSubtitle {
                    Button("Off", systemImage: "captions.bubble") {
                        if session.clearTVExternalSubtitle() {
                            onPrimarySeriesChoice?(.off)
                        }
                    }
                    .accessibilityIdentifier("playback.captions.primary.off")
                }
                if !secondaryTracks.isEmpty {
                    NavigationLink {
                        List {
                            SecondarySubtitlePicker(session: session, tracks: secondaryTracks).pickerStyle(.inline)
                        }
                        .navigationTitle("Secondary Subtitle")
                    } label: {
                        LabeledContent("Secondary Subtitle", value: selectedSecondaryTitle)
                    }
                    .accessibilityIdentifier("playback.captions.secondary")
                    NavigationLink {
                        SecondarySubtitleSettingsView(session: session, showsEnableSwitch: true,
                                                      scopedColor: secondaryColor, scopedSize: secondarySize,
                                                      scopedSpacing: secondarySpacing)
                    } label: {
                        Label("Secondary Subtitle Settings", systemImage: "slider.horizontal.3")
                    }
                    .accessibilityIdentifier("playback.captions.secondary.settings")
                }
                if let downloadTarget {
                    Button("Download Subtitles", systemImage: "magnifyingglass") {
                        guard isDownloadCurrent(downloadTarget) else { return }
                        subtitleDownload = downloadTarget
                    }
                    .accessibilityIdentifier("playback.captions.download")
                    .focused($downloadFocused)
                }
            }
        }
        .onChange(of: downloadTarget) { _, current in
            if subtitleDownload != current { subtitleDownload = nil }
        }
        .sheet(item: $subtitleDownload, onDismiss: { downloadFocused = true }) { target in
            if let client = session.remoteSubtitleClient(for: target) {
                RemoteSubtitleDownloadView(jellyfinClient: client, initialLanguage: initialDownloadLanguage,
                                           savedLanguages: savedSubtitleSearchLanguages,
                                           isCurrent: { isDownloadCurrent(target) }) { track in
                    session.selectDownloadedSubtitle(track, for: target)
                }
            }
        }
    }

    private var primaryPicker: PrimarySubtitlePicker {
        PrimarySubtitlePicker(title: "Primary Subtitle", session: session, onPrimarySeriesChoice: onPrimarySeriesChoice)
    }

    private var primaryTimingTrackID: Int? {
        guard session.offersPrimarySubtitleDelay else { return nil }
        return session.hasTVPrimaryBitmapTiming ? session.selectedExternalSubtitle : primaryTextTrack?.id
    }

    private var primaryTextTrack: PlaybackSubtitleTrack? {
        guard session.offersPrimarySubtitleDelay, let selected = session.selectedExternalSubtitle else { return nil }
        return session.externalPrimarySubtitleTracks.first { $0.id == selected && $0.savedFormat == .text }
    }

    private var selectedSecondaryTitle: String {
        session.secondarySubtitleTracks.first { $0.id == session.selectedSecondaryExternalSubtitle }?.title
            ?? String(localized: "Off")
    }
}

private struct TVPrimarySubtitleOffset: View {
    let session: NativePlayerSession
    let trackID: Int
    @Binding var offset: Double
    @Environment(\.dismiss) private var dismiss

    private var canAdjust: Bool { session.offersPrimarySubtitleDelay && session.selectedExternalSubtitle == trackID }
    private var shownOffset: Double { min(CaptionAppearance.maximumVerticalOffset, max(0, offset)) }

    var body: some View {
        Form {
            Text(shownOffset, format: .percent.precision(.fractionLength(0)))
                .accessibilityIdentifier("playback.primarySubtitleOffset.value")
            Button("Decrease", systemImage: "arrow.down") { step(raising: false) }
                .disabled(offset == 0)
                .accessibilityIdentifier("playback.primarySubtitleOffset.decrease")
            Button("Increase", systemImage: "arrow.up") { step(raising: true) }
                .disabled(offset == CaptionAppearance.maximumVerticalOffset)
                .accessibilityIdentifier("playback.primarySubtitleOffset.increase")
        }
        .navigationTitle("Vertical Offset")
        .onChange(of: canAdjust) { _, available in
            if !available { dismiss() }
        }
    }

    private func step(raising: Bool) {
        if canAdjust { offset = JellyfinTVCaptionPreferences.steppedOffset(from: offset, raising: raising) }
    }
}

private struct TVPrimarySubtitleSize: View {
    let session: NativePlayerSession
    let trackID: Int
    @Binding var size: Double
    @Environment(\.dismiss) private var dismiss

    private var canAdjust: Bool { session.offersPrimarySubtitleDelay && session.selectedExternalSubtitle == trackID }

    var body: some View {
        Form {
            Text(size, format: .number.precision(.fractionLength(0)))
                .accessibilityIdentifier("playback.primarySubtitleSize.value")
            Button("Decrease", systemImage: "minus") { step(-2) }
                .disabled(size <= CaptionAppearance.minimumTextSize)
                .accessibilityIdentifier("playback.primarySubtitleSize.decrease")
            Button("Increase", systemImage: "plus") { step(2) }
                .disabled(size >= CaptionAppearance.maximumTextSize)
                .accessibilityIdentifier("playback.primarySubtitleSize.increase")
        }
        .navigationTitle("Subtitle Size")
        .onChange(of: canAdjust) { _, available in
            if !available { dismiss() }
        }
    }

    private func step(_ delta: Double) {
        if canAdjust { size += delta }
    }
}

private struct TVPrimarySubtitleTiming: View {
    let session: NativePlayerSession
    let trackID: Int
    let requiresBitmap: Bool
    @Environment(\.dismiss) private var dismiss

    private var canAdjust: Bool {
        session.offersPrimarySubtitleDelay && session.selectedExternalSubtitle == trackID
            && (!requiresBitmap || session.hasTVPrimaryBitmapTiming)
    }

    var body: some View {
        SubtitleDelayPanel(milliseconds: Binding(
            get: { session.primarySubtitleDelayMilliseconds },
            set: { if canAdjust { session.setPrimarySubtitleDelay($0) } }
        ), preview: { canAdjust ? session.primarySubtitlePreview : nil }) { dismiss() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: canAdjust) { _, available in
                if !available { dismiss() }
            }
    }
}

private struct TVSecondarySubtitleTiming: View {
    let session: NativePlayerSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SubtitleDelayPanel(milliseconds: Binding(
            get: { session.secondarySubtitleDelayMilliseconds },
            set: { session.setSecondarySubtitleDelay(Double($0) / 1_000) }
        ), track: .secondary, preview: { session.secondarySubtitlePreview }) { dismiss() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif

private struct SecondarySubtitleSize: View {
    @Binding var adjustment: Double

    var body: some View {
        Form {
            Text(Self.title(for: adjustment))
                .accessibilityIdentifier("playback.captions.secondary.size.value")
            Button("Decrease", systemImage: "minus") { step(increasing: false) }
                .disabled(adjustment <= JellyfinSecondaryCaptionSizes.minimumAdjustment)
                .accessibilityIdentifier("playback.captions.secondary.size.decrease")
            Button("Increase", systemImage: "plus") { step(increasing: true) }
                .disabled(adjustment >= JellyfinSecondaryCaptionSizes.maximumAdjustment)
                .accessibilityIdentifier("playback.captions.secondary.size.increase")
        }
        .navigationTitle("Subtitle Size")
    }

    static func title(for adjustment: Double) -> String {
        adjustment == 0 ? String(localized: "Default") : String(format: "%+.0f%%", adjustment)
    }

    private func step(increasing: Bool) {
        adjustment = JellyfinSecondaryCaptionSizes.steppedAdjustment(adjustment, increasing: increasing)
    }
}

private struct SecondarySubtitleOffset: View {
    @Binding var offset: Double

    var body: some View {
        Form {
            Text(Self.title(for: offset))
                .accessibilityIdentifier("playback.captions.secondary.offset.value")
            Button("Decrease", systemImage: "minus") { step(raising: false) }
                .disabled(offset == 0)
                .accessibilityIdentifier("playback.captions.secondary.offset.decrease")
            Button("Increase", systemImage: "plus") { step(raising: true) }
                .disabled(offset == JellyfinSecondaryCaptionSpacing.maximumOffset)
                .accessibilityIdentifier("playback.captions.secondary.offset.increase")
        }
        .navigationTitle("Vertical Offset")
    }

    static func title(for offset: Double) -> String {
        let shown = JellyfinSecondaryCaptionSpacing.rendered(offset)
        return shown == 0 ? String(localized: "Default") : "+" + shown.formatted(.percent)
    }

    private func step(raising: Bool) {
        offset = JellyfinSecondaryCaptionSpacing.steppedOffset(from: offset, raising: raising)
    }
}

struct NativeSubtitleOverlay: View {
    let session: NativePlayerSession
    let primaryAppearance: CaptionAppearance
    var videoGravity: AVLayerVideoGravity = .resizeAspect
    var previewsTextAboveControls = false
    var previewsPrimaryPosition = false
    var secondaryColor: JellyfinSecondaryCaptionColors.Choice? = nil
    var secondarySizeAdjustment: Double? = nil
    var secondarySpacing: Double? = nil
    var usesJellyfinIPhoneTextLayout = false
    var textEffects: CaptionTextEffects?
    var minimumIndependentSubtitleInset: CGFloat = 0
    @AppStorage(SecondarySubtitleAppearance.storageKey) private var stored = Data()

    var body: some View {
        ZStack {
            if let frame = session.subtitleBitmap { bitmapOverlay(frame) }
            if session.subtitleText != nil || session.secondarySubtitleText != nil {
                let appearance = SecondarySubtitleAppearance(data: stored)
                GeometryReader { geometry in
                    let scale = textSizeScale(forHeight: geometry.size.height)
                    #if os(tvOS)
                    let usesIndependentPosition = session.selectedExternalSubtitle == nil
                        || session.subtitleBitmap != nil || session.hasTVPrimaryBitmapTiming
                    #else
                    let usesIndependentPosition = session.selectedExternalSubtitle == nil || session.subtitleBitmap != nil
                    #endif
                    if let secondary = session.secondarySubtitlePresentation, usesIndependentPosition {
                        // Native and image captions have their own positioning.
                        let offset = geometry.size.height * JellyfinSecondaryCaptionSpacing.rendered(
                            secondarySpacing ?? appearance.separation
                        )
                        secondaryText(secondary, appearance: appearance, scale: scale)
                            .padding(.top, max(68 + offset, minimumIndependentSubtitleInset))
                            .padding(.horizontal)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    } else {
                        VStack(spacing: appearance.spacing(forHeight: geometry.size.height, adjustment: secondarySpacing)) {
                            if let secondary = session.secondarySubtitlePresentation {
                                secondaryText(secondary, appearance: appearance, scale: scale)
                            }
                            if let primary = session.primarySubtitlePresentation {
                                NativeCaptionText(text: primary.text, appearance: primaryAppearance,
                                                  textSizeScale: scale, effects: textEffects, styledRuns: primary.styledRuns)
                                    .accessibilityIdentifier("playback.subtitleText")
                            }
                        }
                        .padding(.horizontal)
                        .padding(previewsTextAboveControls ? .top : .bottom, textInset(in: geometry.size))
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: previewsTextAboveControls ? .top : .bottom)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func textInset(in size: CGSize) -> CGFloat {
        guard previewsTextAboveControls else {
            let height = usesJellyfinIPhoneTextLayout ? visiblePictureHeight(in: size) : size.height
            return 44 + height * primaryAppearance.renderedOffset
        }
        guard previewsPrimaryPosition else { return 68 }
        // Keep the real cue above AVKit's tab while previewing the same upward movement.
        let distanceFromHighest = CaptionAppearance.maximumVerticalOffset - primaryAppearance.renderedOffset
        return 68 + size.height * 0.75 * distanceFromHighest
    }

    private func textSizeScale(forHeight height: CGFloat) -> CGFloat {
        #if os(iOS)
        if usesJellyfinIPhoneTextLayout {
            return JellyfinIPhoneCaptionProfiles.playbackTextScale(viewportHeight: height)
        }
        #endif
        return 1
    }

    private func visiblePictureHeight(in size: CGSize) -> CGFloat {
        let presentation = session.subtitlePresentationSize
        guard presentation.width > 0, presentation.height > 0 else { return size.height }
        let viewport = CGRect(origin: .zero, size: size)
        let picture = videoRect(size: presentation, in: viewport).intersection(viewport)
        return picture.isEmpty ? size.height : picture.height
    }

    private func bitmapOverlay(_ frame: PGSSubtitleFrame) -> some View {
        GeometryReader { geometry in
            let viewport = CGRect(origin: .zero, size: geometry.size)
            let presentation = session.subtitlePresentationSize
            let videoSize = presentation.width > 0 && presentation.height > 0 ? presentation : frame.canvasSize
            let video = videoRect(size: videoSize, in: viewport)
            let scaleX = video.width / frame.canvasSize.width
            let scaleY = video.height / frame.canvasSize.height
            ForEach(Array(frame.pictures.enumerated()), id: \.offset) { _, picture in
                Image(picture.image, scale: 1, label: Text("Subtitles"))
                    .resizable()
                    .frame(width: picture.bounds.width * scaleX, height: picture.bounds.height * scaleY)
                    .position(x: video.minX + picture.bounds.midX * scaleX, y: video.minY + picture.bounds.midY * scaleY)
                    .accessibilityIdentifier("playback.subtitleBitmap")
            }
        }
        .clipped()
    }

    private func videoRect(size: CGSize, in viewport: CGRect) -> CGRect {
        switch videoGravity {
        case .resize:
            return viewport
        case .resizeAspectFill:
            let scale = max(viewport.width / size.width, viewport.height / size.height)
            let width = size.width * scale, height = size.height * scale
            return CGRect(x: viewport.midX - width / 2, y: viewport.midY - height / 2, width: width, height: height)
        default:
            return AVMakeRect(aspectRatio: size, insideRect: viewport)
        }
    }

    private func secondaryText(_ cue: PlaybackSubtitlePresentation, appearance: SecondarySubtitleAppearance,
                               scale: CGFloat) -> some View {
        NativeCaptionText(text: cue.text, appearance: appearance.style(basedOn: primaryAppearance, color: secondaryColor,
                                                                      sizeAdjustment: secondarySizeAdjustment),
                          textSizeScale: scale, effects: textEffects, styledRuns: cue.styledRuns)
            .accessibilityIdentifier("playback.secondarySubtitleText")
    }
}

private struct SecondarySubtitleSettingsPresentation: View {
    let session: NativePlayerSession
    var adjustDelay: (() -> Void)?
    var color: Binding<JellyfinSecondaryCaptionColors.Choice>?
    var size: Binding<Double>?
    var spacing: Binding<Double>?
    @Environment(\.dismiss) private var dismiss

    private var openDelay: (() -> Void)? {
        guard let adjustDelay else { return nil }
        return {
            dismiss()
            adjustDelay()
        }
    }

    var body: some View {
        NavigationStack {
            SecondarySubtitleSettingsView(session: session, scopedColor: color, scopedSize: size,
                                          scopedSpacing: spacing, adjustDelay: openDelay)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
    }
}

private struct SecondarySubtitleSettingsView: View {
    let session: NativePlayerSession
    var showsEnableSwitch = false
    var scopedColor: Binding<JellyfinSecondaryCaptionColors.Choice>? = nil
    var scopedSize: Binding<Double>? = nil
    var scopedSpacing: Binding<Double>? = nil
    var adjustDelay: (() -> Void)? = nil
    @AppStorage(SecondarySubtitleAppearance.storageKey) private var stored = Data()
    #if os(tvOS)
    @AppStorage(SecondarySubtitleRules.enabledPreferenceKey) private var isEnabled = false
    #endif

    var body: some View {
        Form {
            #if os(tvOS)
            if showsEnableSwitch {
                Toggle("Secondary Subtitles", isOn: $isEnabled)
                    .accessibilityIdentifier("playback.captions.secondary.enabled")
            }
            #endif
            Section("Timing") {
                #if os(tvOS)
                if showsEnableSwitch {
                    NavigationLink {
                        TVSecondarySubtitleTiming(session: session)
                    } label: {
                        LabeledContent("Delay", value: delayLabel)
                    }
                    .accessibilityIdentifier("playback.secondarySubtitleDelay.open")
                } else {
                    legacyTimingControls
                }
                #else
                if let adjustDelay {
                    Button(action: adjustDelay) {
                        LabeledContent("Delay", value: delayLabel)
                    }
                    .accessibilityIdentifier("playback.secondarySubtitleDelay.open")
                } else {
                    legacyTimingControls
                }
                #endif
            }
            Section("Appearance") {
                foregroundPicker
                sizePicker
                spacingPicker
                Button("Restore Appearance Defaults", action: restoreAppearanceDefaults)
                    #if os(tvOS)
                    .disabled(showsEnableSwitch && (scopedColor == nil || scopedSize == nil || scopedSpacing == nil))
                    .accessibilityIdentifier("playback.captions.secondary.appearance.reset")
                    #endif
            }
        }
        .navigationTitle("Secondary Subtitle")
    }

    private var delayMilliseconds: Int { session.secondarySubtitleDelayMilliseconds }

    @ViewBuilder private var legacyTimingControls: some View {
        #if os(tvOS)
        Button("Show Earlier", systemImage: "minus") { adjustDelay(by: -100) }
            .disabled(delayMilliseconds <= -SecondarySubtitleRules.maximumDelayMilliseconds)
        LabeledContent("Delay", value: delayLabel)
        Button("Show Later", systemImage: "plus") { adjustDelay(by: 100) }
            .disabled(delayMilliseconds >= SecondarySubtitleRules.maximumDelayMilliseconds)
        #else
        Stepper(onIncrement: { adjustDelay(by: 100) }, onDecrement: { adjustDelay(by: -100) }) {
            LabeledContent("Delay", value: delayLabel)
        }
        #endif
        if delayMilliseconds != 0 {
            Button("Reset Delay") { session.setSecondarySubtitleDelay(0) }
        }
    }

    @ViewBuilder private var foregroundPicker: some View {
        if let scopedColor {
            NavigationLink {
                List {
                    Picker("Text Fill Color", selection: scopedColor) {
                        ForEach(JellyfinSecondaryCaptionColors.Choice.allCases) { choice in
                            Text(choice.title).tag(choice)
                                .accessibilityIdentifier("playback.captions.secondary.foreground.\(choice == .matchPrimary ? "default" : choice.rawValue)")
                        }
                    }
                    .pickerStyle(.inline)
                }
                .navigationTitle("Text Fill Color")
            } label: {
                LabeledContent {
                    Text(scopedColor.wrappedValue.title)
                } label: {
                    Text("Text Fill Color")
                }
            }
            .accessibilityIdentifier("playback.captions.secondary.foreground")
        } else if !showsEnableSwitch {
            legacyForegroundPicker
        }
    }

    private var legacyForegroundPicker: some View {
        Picker("Text Color", selection: setting(\.foreground)) {
            Text("Match Primary").tag(nil as CaptionAppearance.Foreground?)
            ForEach(CaptionAppearance.Foreground.allCases) { foreground in
                Label(foreground.rawValue.capitalized, systemImage: "circle.fill").tag(Optional(foreground))
            }
        }
    }

    @ViewBuilder private var sizePicker: some View {
        if let scopedSize {
            NavigationLink {
                SecondarySubtitleSize(adjustment: scopedSize)
            } label: {
                LabeledContent("Subtitle Size", value: SecondarySubtitleSize.title(for: scopedSize.wrappedValue))
            }
            .accessibilityIdentifier("playback.captions.secondary.size.open")
        } else if !showsEnableSwitch {
            legacySizePicker
        }
    }

    private var legacySizePicker: some View {
        Picker("Text Size", selection: setting(\.textSize)) {
            Text("Match Primary").tag(nil as Double?)
            ForEach([14.0, 17, 20, 23, 26, 32, 40, 48], id: \.self) { size in
                Text(size.formatted()).tag(Optional(size))
            }
        }
    }

    private func restoreAppearanceDefaults() {
        let legacy = SecondarySubtitleAppearance(data: stored)
        var appearance = SecondarySubtitleAppearance()
        if let scopedColor {
            appearance.foreground = legacy.foreground
            scopedColor.wrappedValue = .matchPrimary
        }
        if let scopedSize {
            appearance.textSize = legacy.textSize
            scopedSize.wrappedValue = 0
        }
        if let scopedSpacing {
            appearance.separation = legacy.separation
            scopedSpacing.wrappedValue = 0
        }
        stored = appearance.data
    }

    @ViewBuilder private var spacingPicker: some View {
        if let scopedSpacing {
            NavigationLink {
                SecondarySubtitleOffset(offset: scopedSpacing)
            } label: {
                LabeledContent("Vertical Offset", value: SecondarySubtitleOffset.title(for: scopedSpacing.wrappedValue))
            }
            .accessibilityIdentifier("playback.captions.secondary.offset")
        } else if !showsEnableSwitch {
            legacySpacingPicker
        }
    }

    private var legacySpacingPicker: some View {
        Picker("Vertical Offset", selection: setting(\.separation)) {
            Text("Default").tag(0.0)
                .accessibilityIdentifier("playback.captions.secondary.offset.default")
            ForEach([2, 4, 6], id: \.self) { percent in
                let offset = Double(percent) / 100
                Text(offsetTitle(offset)).tag(offset)
                    .accessibilityIdentifier("playback.captions.secondary.offset.\(percent)")
            }
        }
    }

    private func offsetTitle(_ offset: Double) -> String {
        offset == 0 ? String(localized: "Default") : "+" + offset.formatted(.percent)
    }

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
