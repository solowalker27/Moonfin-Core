import SwiftUI

struct NativeTitleRatings {
    let community: Double?
    let critic: Double?

    init?(item: MediaItem) {
        community = Self.rating(item.communityRating, maximum: 10)
        critic = Self.rating(item.criticRating, maximum: 100)
        guard community != nil || critic != nil else { return nil }
    }

    private static func rating(_ score: Double?, maximum: Double) -> Double? {
        guard let score, score.isFinite, score > 0, score <= maximum else { return nil }
        return score
    }
}

struct NativeTitleMediaDetails {
    let sourceID: String?
    let sourceName: String?
    let container: String?
    let bitRate: Int?
    let size: Int64?
    let tracks: [PlaybackInformation.Track]
    let plexPreplayCaptions: PlexPreplayCaptions?
    let plexPreplayAudio: PlexPreplayAudio?

    var video: [PlaybackInformation.Track] { tracks.filter { $0.kind == .video } }
    var audio: [PlaybackInformation.Track] { tracks.filter { $0.kind == .audio } }
    var subtitles: [PlaybackInformation.Track] { tracks.filter { $0.kind == .subtitle } }
    var hasTechnicalFacts: Bool { container != nil || bitRate != nil || size != nil || !video.isEmpty }

    init?(item: MediaItem, sourceID: String?) {
        let primary = item.mediaSources?.first
        let source = item.mediaSources?.first { $0.id == sourceID } ?? primary
        let information = source?.mediaInformation
        self.sourceID = source?.id
        plexPreplayCaptions = source?.plexPreplayCaptions
        plexPreplayAudio = source?.plexPreplayAudio
        sourceName = Self.nonempty(source?.name)
        container = Self.nonempty(information?.container ?? source?.container)?.uppercased()
        bitRate = information?.bitRate
        size = information?.size
        let sourceTracks = information?.tracks ?? []
        tracks = sourceTracks.isEmpty && source?.id == primary?.id ? item.mediaStreams?.tracks ?? [] : sourceTracks
        guard sourceName != nil || container != nil || bitRate != nil || size != nil || !tracks.isEmpty
                || plexPreplayCaptions != nil || plexPreplayAudio != nil else { return nil }
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

private struct JellyfinPreplayAudioChoice: Identifiable {
    let id: Int
    let name: String
    let codec: String?
    let isDefault: Bool

    static func choices(_ tracks: [PlaybackInformation.Track], locale: Locale) -> [Self] {
        let tracksByID = Dictionary(grouping: tracks, by: \.id)
        let eligible = tracks.filter { tracksByID[$0.id]?.count == 1 }
        let named = eligible.map { track in
            let language = track.language.map { locale.localizedString(forLanguageCode: $0) ?? $0 }
            let name = track.displayTitle ?? track.title ?? language ?? String(localized: "Track \(track.id)", locale: locale)
            return (track, name)
        }
        let tracksByName = Dictionary(grouping: named) { $0.1 }
        return named.map { track, name in
            let label = tracksByName[name]?.count == 1 ? name : String(localized: "\(name) (Track \(track.id))", locale: locale)
            return Self(id: track.id, name: label, codec: track.codec, isDefault: track.isDefault)
        }
    }
}

#if os(iOS)
struct JellyfinPhonePreplayAudioPicker: View {
    let sourceID: String
    let tracks: [PlaybackInformation.Track]
    let isCurrent: @MainActor () -> Bool
    @Binding var selection: PlaybackTrackSelection
    @Environment(\.locale) private var locale
    @State private var showsChoices = false

    private var current: Int? { selection.sourceID == sourceID ? selection.audioIndex : nil }

    var body: some View {
        let choices = JellyfinPreplayAudioChoice.choices(tracks, locale: locale)
        if choices.count > 1 {
            let automatic = String(localized: "Automatic", locale: locale)
            let selected = choices.first { $0.id == current }?.name ?? automatic
            Button {
                guard isCurrent() else { return }
                showsChoices = true
            } label: {
                LabeledContent {
                    Text(selected).foregroundStyle(.secondary)
                } label: {
                    Label("Audio", systemImage: "waveform")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(Text("Audio"))
            .accessibilityValue(selected)
            .sheet(isPresented: $showsChoices) {
                NavigationStack {
                    List {
                        row(automatic, id: nil, details: nil)
                        ForEach(choices) { choice in
                            let details = [choice.codec, choice.isDefault ? String(localized: "Default", locale: locale) : nil]
                                .compactMap { $0 }.joined(separator: " · ")
                            row(choice.name, id: choice.id, details: details.isEmpty ? nil : details)
                        }
                    }
                    .navigationTitle("Audio Track")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showsChoices = false }
                        }
                    }
                }
            }
            .onChange(of: sourceID) { showsChoices = false }
        }
    }

    private func row(_ name: String, id: Int?, details: String?) -> some View {
        let isSelected = current == id
        return Button {
            guard isCurrent() else {
                showsChoices = false
                return
            }
            selection.changeSource(to: sourceID)
            selection.audioIndex = id
            showsChoices = false
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name)
                    if let details { Text(details).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer()
                if isSelected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(name))
        .accessibilityValue(details ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif

#if os(tvOS)
struct JellyfinTVMediaVersionPicker: View {
    let sources: [MediaItem.Source]
    @Binding var selection: String?
    @Environment(\.locale) private var locale

    private var choices: [TVPreplayChoice<String>] {
        sources.enumerated().map { index, source in
            TVPreplayChoice(id: source.id, name: name(for: source, at: index), details: details(for: source))
        }
    }

    var body: some View {
        TVPreplayChoicePicker("Version", sheetTitle: LocalizedStringResource("Select Version"), systemImage: "film.stack",
                              choices: choices, selection: $selection) { _ in EmptyView() }
    }

    private func name(for source: MediaItem.Source, at index: Int) -> String {
        if let name = source.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        let number = (index + 1).formatted(.number.locale(locale))
        return String(localized: "Version \(number)", locale: locale)
    }

    private func details(for source: MediaItem.Source) -> String? {
        var details: [String] = []
        let container = (source.mediaInformation?.container ?? source.container)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let container, !container.isEmpty { details.append(container.uppercased()) }
        if let bitrate = source.mediaInformation?.bitRate, bitrate > 0 {
            let formatted = (Double(bitrate) / 1_000_000).formatted(.number.precision(.fractionLength(1)).locale(locale))
            details.append(String(localized: "\(formatted) Mbps", locale: locale))
        }
        return details.isEmpty ? nil : details.joined(separator: " · ")
    }
}

struct JellyfinTVPreplayAudioPicker: View {
    let sourceID: String
    let tracks: [PlaybackInformation.Track]
    @Binding var selection: PlaybackTrackSelection
    @Environment(\.locale) private var locale

    private var choices: [TVPreplayChoice<Int>] {
        JellyfinPreplayAudioChoice.choices(tracks, locale: locale).map {
            TVPreplayChoice(id: $0.id, name: $0.name, details: $0.codec)
        }
    }

    var body: some View {
        let choices = choices
        if choices.count > 1 {
            TVPreplayChoicePicker("Audio", sheetTitle: LocalizedStringResource("Audio Track"), systemImage: "waveform",
                                  choices: choices, selection: Binding(
                                    get: { selection.sourceID == sourceID ? selection.audioIndex : nil },
                                    set: { index in
                                        selection.changeSource(to: sourceID)
                                        selection.audioIndex = index
                                    }
                                  )) { _ in EmptyView() }
        }
    }

}

struct JellyfinTVPreplaySubtitlePicker: View {
    let sourceID: String
    let tracks: [PlaybackInformation.Track]
    @Binding var selection: PlaybackTrackSelection
    var remoteDownload: JellyfinTVPreplaySubtitleDownload?
    @Environment(\.locale) private var locale

    private var choices: [TVPreplayChoice<PlaybackSubtitleChoice>] {
        let tracksByID = Dictionary(grouping: tracks, by: \.id)
        let eligible = tracks.filter { tracksByID[$0.id]?.count == 1 }
        let ordered = eligible.filter { !isExternal($0) } + eligible.filter { isExternal($0) }
        let names = ordered.map { ($0, name(for: $0)) }
        let tracksByName = Dictionary(grouping: names) { $0.1 }
        return names.map { track, name in
            let label = tracksByName[name]?.count == 1 ? name : String(localized: "\(name) (Track \(track.id))", locale: locale)
            return TVPreplayChoice(id: .track(track.id), name: label, details: details(for: track))
        }
    }

    var body: some View {
        let choices = choices
        if !choices.isEmpty || remoteDownload != nil {
            let off = TVPreplayChoice<PlaybackSubtitleChoice>(id: .off, name: String(localized: "Off", locale: locale), details: nil)
            TVPreplayChoicePicker("Subtitles", sheetTitle: LocalizedStringResource("Subtitle Track"), systemImage: "captions.bubble",
                                  choices: [off] + choices, selection: Binding(
                                    get: {
                                        guard selection.sourceID == sourceID, selection.subtitles != .automatic else { return nil }
                                        return selection.subtitles
                                    },
                                    set: { choice in
                                        selection.changeSource(to: sourceID)
                                        selection.subtitles = choice ?? .automatic
                                    }
                                  )) { pickerIsPresented in
                if let remoteDownload {
                    JellyfinTVPreplaySubtitleDownloadButton(download: remoteDownload) {
                        pickerIsPresented.wrappedValue = false
                    }
                }
            }
        }
    }

    private func name(for track: PlaybackInformation.Track) -> String {
        let language = track.language.map { locale.localizedString(forLanguageCode: $0) ?? $0 }
        return track.displayTitle ?? track.title ?? language ?? String(localized: "Track \(track.id)", locale: locale)
    }

    private func isExternal(_ track: PlaybackInformation.Track) -> Bool {
        track.isExternal == true || track.deliveryMethod == "external"
    }

    private func details(for track: PlaybackInformation.Track) -> String {
        let location: String
        if isExternal(track) {
            location = String(localized: "External", locale: locale)
        } else if track.deliveryMethod == "embed" {
            location = String(localized: "Embedded", locale: locale)
        } else {
            location = String(localized: "Internal", locale: locale)
        }
        return [track.codec, location].compactMap { $0 }.joined(separator: " · ")
    }
}

struct JellyfinTVPreplaySubtitleDownload {
    let client: RemoteSubtitleDownloadClient
    let initialLanguage: String
    let isCurrent: @MainActor () -> Bool
    let activate: @MainActor (DownloadedSubtitleSelection) async throws -> Bool
}

private struct JellyfinTVPreplaySubtitleDownloadButton: View {
    let download: JellyfinTVPreplaySubtitleDownload
    let didInstall: () -> Void
    @AppStorage(JellyfinTVSavedSubtitleSearchLanguages.storageKey) private var savedSubtitleSearchLanguages = ""
    @State private var showsSearch = false
    @State private var installed = false
    @FocusState private var focused: Bool

    private var savedSearchProvider: (@MainActor () async throws -> [RemoteSubtitleResult])? {
        let codes = JellyfinTVSavedSubtitleSearchLanguages.requestCodes(
            for: JellyfinTVSavedSubtitleSearchLanguages.selected(in: savedSubtitleSearchLanguages)
        )
        guard !codes.isEmpty else { return nil }
        return { try await download.client.searchSavedLanguages(codes) }
    }

    var body: some View {
        Button {
            guard download.isCurrent() else { return }
            installed = false
            showsSearch = true
        } label: {
            HStack {
                Label("Download Subtitles", systemImage: "magnifyingglass")
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("detail.subtitles.download")
        .focused($focused)
        .sheet(isPresented: $showsSearch, onDismiss: {
            if installed { didInstall() }
            else { focused = true }
        }) {
            RemoteSubtitleDownloadView<RemoteSubtitleResult, DownloadedSubtitleSelection>(
                initialLanguage: download.initialLanguage,
                savedSearchProvider: savedSearchProvider,
                searchProvider: { try await download.client.search(language: $0) },
                download: { try await download.client.download($0, isCurrent: download.isCurrent) },
                isCurrent: download.isCurrent,
                activate: {
                    installed = try await download.activate($0)
                    return installed
                }
            )
        }
    }
}

private struct TVPreplayChoice<Value: Hashable>: Identifiable {
    let id: Value?
    let name: String
    let details: String?
}

private struct TVPreplayChoicePicker<Value: Hashable, AdditionalOptions: View>: View {
    let title: LocalizedStringKey
    let sheetTitle: LocalizedStringResource
    let systemImage: String
    let choices: [TVPreplayChoice<Value>]
    let additionalOptions: (Binding<Bool>) -> AdditionalOptions
    @Binding var selection: Value?
    @Environment(\.locale) private var locale
    @State private var showsChoices = false
    @FocusState private var buttonFocused: Bool

    init(_ title: LocalizedStringKey, sheetTitle: LocalizedStringResource, systemImage: String,
         choices: [TVPreplayChoice<Value>], selection: Binding<Value?>,
         @ViewBuilder additionalOptions: @escaping (Binding<Bool>) -> AdditionalOptions) {
        self.title = title
        self.sheetTitle = sheetTitle
        self.systemImage = systemImage
        self.choices = choices
        self.additionalOptions = additionalOptions
        _selection = selection
    }

    private var automatic: TVPreplayChoice<Value> {
        TVPreplayChoice(id: nil, name: String(localized: "Automatic", locale: locale), details: nil)
    }

    private var current: TVPreplayChoice<Value> {
        choices.first { $0.id == selection } ?? automatic
    }

    private var choicesInDisplayOrder: [TVPreplayChoice<Value>] {
        // Apple TV enters the list at its first row.
        [current] + ([automatic] + choices).filter { $0.id != current.id }
    }

    var body: some View {
        Button {
            showsChoices = true
        } label: {
            HStack {
                Label(title, systemImage: systemImage)
                Text(current.name).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(Text(title))
        .accessibilityValue(current.name)
        .focused($buttonFocused)
        .sheet(isPresented: $showsChoices, onDismiss: { buttonFocused = true }) {
            NavigationStack {
                List {
                    ForEach(choicesInDisplayOrder) { row($0) }
                    additionalOptions($showsChoices)
                }
                .navigationTitle(Text(sheetTitle))
            }
        }
    }

    private func row(_ choice: TVPreplayChoice<Value>) -> some View {
        let isSelected = choice.id == current.id
        return Button {
            selection = choice.id
            showsChoices = false
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(choice.name)
                    if let details = choice.details {
                        Text(details).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if isSelected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice.name)
        .accessibilityValue(choice.details ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif

struct NativePremiereRatingsStrip: View {
    let ratings: NativeTitleRatings
    @Environment(\.locale) private var locale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { scores }
            VStack(spacing: 12) { scores }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.premiere.ratings")
    }

    @ViewBuilder private var scores: some View {
        if let community = ratings.community {
            let value = community.formatted(.number.precision(.fractionLength(1)).locale(locale))
            score("Community Rating", label: "\(value) / 10", spoken: String(localized: "\(value) out of 10", locale: locale),
                  symbol: "star.fill", id: "community")
        }
        if let critic = ratings.critic {
            let value = (critic / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
            score("Critic Rating", label: value, spoken: value, symbol: "checkmark.seal.fill", id: "critics")
        }
    }

    private func score(_ title: LocalizedStringKey, label: String, spoken: String, symbol: String, id: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.callout.bold()).monospacedDigit()
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(spoken)
        .accessibilityIdentifier("detail.premiere.rating.\(id)")
    }
}

struct NativePremiereMediaSections<Version: View>: View {
    let details: NativeTitleMediaDetails?
    let showsVersions: Bool
    let version: Version
    var trackSelection: Binding<PlaybackTrackSelection>?
    @AppStorage("maximumBitrate") private var maximumBitrate = 0
    @Environment(\.locale) private var locale

    var body: some View {
        if showsVersions || details?.audio.isEmpty == false || details?.subtitles.isEmpty == false
            || details?.plexPreplayCaptions != nil || details?.plexPreplayAudio != nil {
            section("Audio and Subtitles", id: "tracks") {
                VStack(alignment: .leading, spacing: 14) {
                    version
                    trackPickers
                    trackGroup("Audio", tracks: details?.audio ?? [])
                    trackGroup("Subtitles", tracks: details?.subtitles ?? [])
                }
            }
        }
        if let details, details.hasTechnicalFacts || (!showsVersions && details.sourceName != nil) {
            section("File Details", id: "file") {
                VStack(alignment: .leading, spacing: 10) {
                    if !showsVersions { fact("File", details.sourceName) }
                    fact("Container", details.container)
                    fact("Source Bitrate", bitRate(details.bitRate))
                    fact("File Size", details.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) })
                    ForEach(details.video) { track in
                        fact("Video Codec", track.codec)
                        fact("Resolution", track.resolution)
                        fact("Dynamic Range", track.range)
                        fact("Frame Rate", frameRate(track.frameRate))
                    }
                }
            }
        }
    }

    @ViewBuilder private var trackPickers: some View {
        if let trackSelection, let details, details.plexPreplayCaptions != nil || details.plexPreplayAudio != nil {
            let captions = details.plexPreplayCaptions
            let subtitles = captions?.choices ?? []
            NativePlaybackTrackPickers(audio: details.plexPreplayAudio?.choices.map { .init(id: $0.id, title: $0.title) } ?? [],
                                       subtitles: subtitles.map { choice in
                                           var title = choice.title
                                           let sharesDirectTitle = captions?.files.isEmpty == false && choice.splitEncoding == .subRipSidecar
                                               && subtitles.contains { $0.embeddedIdentity != nil && $0.title == choice.title }
                                           if choice.splitEncoding == .cappedSubRipSidecar || sharesDirectTitle {
                                               let external = String(localized: LocalizedStringResource("External", locale: locale))
                                               title = "\(title) (\(external) SRT)"
                                           }
                                           if choice.requiresTranscoding {
                                               title = String(localized: "\(title) (Plex Transcoding)", locale: locale)
                                           }
                                           return .init(id: choice.id, title: title)
                                       },
                                       selection: trackSelection, accessibilityPrefix: "detail.premiere",
                                       offersSubtitleOff: details.plexPreplayCaptions?.offersOff(withStreamingBitrate: maximumBitrate) ?? true)
        } else if let trackSelection, let details {
            NativePlaybackTrackPickers(audio: details.audio.map { .init(id: $0.id, title: trackDescription($0).title) },
                                       subtitles: details.subtitles.map { .init(id: $0.id, title: trackDescription($0).title) },
                                       selection: trackSelection, accessibilityPrefix: "detail.premiere")
        }
    }

    private func trackDescription(_ track: PlaybackInformation.Track) -> (title: String, details: String) {
        let language = track.language.map { locale.localizedString(forLanguageCode: $0) ?? $0 }
        let channels = track.channelLayout ?? track.channels.map { String(localized: "\($0) channels", locale: locale) }
        let suppliedTitle = track.title ?? track.displayTitle
        let facts = [language, track.codec, channels].compactMap { $0 }
        let name = suppliedTitle ?? facts.joined(separator: " ")
        let metadata = suppliedTitle == nil ? [] : facts
        let detail = metadata + (track.isForced ? [String(localized: "Forced", locale: locale)] : [])
        return (name.isEmpty ? String(localized: "Track \(track.id)", locale: locale) : name, detail.joined(separator: " · "))
    }

    private func section<Content: View>(_ title: LocalizedStringKey, id: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.premiere.\(id)")
    }

    @ViewBuilder private func trackGroup(_ title: LocalizedStringKey, tracks: [PlaybackInformation.Track]) -> some View {
        if !tracks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(tracks) { track in
                    let description = trackDescription(track)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(description.title)
                        if !description.details.isEmpty {
                            Text(description.details).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func fact(_ label: LocalizedStringKey, _ value: String?) -> some View {
        if let value { LabeledContent(label) { Text(value) } }
    }

    private func bitRate(_ value: Int?) -> String? {
        guard let value else { return nil }
        let megabits = value >= 1_000_000
        let amount = Double(value) / (megabits ? 1_000_000 : 1_000)
        let formatted = amount.formatted(.number.precision(.fractionLength(0...2)).locale(locale))
        return megabits ? String(localized: "\(formatted) Mbps", locale: locale)
            : String(localized: "\(formatted) kbps", locale: locale)
    }

    private func frameRate(_ value: Double?) -> String? {
        guard let value else { return nil }
        let formatted = value.formatted(.number.precision(.fractionLength(0...3)).locale(locale))
        return String(localized: "\(formatted) fps", locale: locale)
    }
}

struct NativePlaybackTrackPickers: View {
    struct Choice: Identifiable {
        let id: Int
        let title: String
    }

    let audio: [Choice]
    let subtitles: [Choice]
    @Binding var selection: PlaybackTrackSelection
    let accessibilityPrefix: String
    var offersSubtitleOff = true
    @Environment(\.locale) private var locale

    var body: some View {
        if !audio.isEmpty {
            Picker("Audio", selection: $selection.audioIndex) {
                Text("Automatic").tag(Int?.none)
                ForEach(audio) { track in
                    Text(choiceName(track, among: audio)).tag(Optional(track.id))
                }
            }
            #if os(iOS)
            .pickerStyle(.menu)
            #endif
            .accessibilityIdentifier("\(accessibilityPrefix).audio")
        }
        if !subtitles.isEmpty {
            Picker("Subtitles", selection: $selection.subtitles) {
                Text("Automatic").tag(PlaybackSubtitleChoice.automatic)
                if offersSubtitleOff { Text("Off").tag(PlaybackSubtitleChoice.off) }
                ForEach(subtitles) { track in
                    Text(choiceName(track, among: subtitles)).tag(PlaybackSubtitleChoice.track(track.id))
                }
            }
            #if os(iOS)
            .pickerStyle(.menu)
            #endif
            .accessibilityIdentifier("\(accessibilityPrefix).subtitles")
        }
    }

    private func choiceName(_ track: Choice, among tracks: [Choice]) -> String {
        guard tracks.filter({ $0.title == track.title }).count > 1 else { return track.title }
        return String(localized: "\(track.title) (Track \(track.id))", locale: locale)
    }
}
