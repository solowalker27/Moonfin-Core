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

#if os(tvOS)
struct JellyfinTVMediaVersionPicker: View {
    let sources: [MediaItem.Source]
    @Binding var selection: String?
    @Environment(\.locale) private var locale
    @State private var showsVersions = false
    @FocusState private var versionButtonFocused: Bool

    private var choices: [TVMediaVersionChoice] {
        [TVMediaVersionChoice(id: .automatic, name: String(localized: "Automatic", locale: locale), details: nil)]
            + sources.enumerated().map { index, source in
                TVMediaVersionChoice(id: .source(source.id), name: name(for: source, at: index), details: details(for: source))
            }
    }

    private var currentVersion: TVMediaVersionChoice {
        let choices = choices
        let selected = selection.map(TVMediaVersionChoice.ID.source) ?? .automatic
        return choices.first { $0.id == selected } ?? choices[0]
    }

    var body: some View {
        Button {
            showsVersions = true
        } label: {
            HStack {
                Label("Version", systemImage: "film.stack")
                Text(currentVersion.name).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("Version")
        .accessibilityValue(currentVersion.name)
        .focused($versionButtonFocused)
        .sheet(isPresented: $showsVersions, onDismiss: { versionButtonFocused = true }) {
            JellyfinTVMediaVersionSheet(choices: choices, selected: currentVersion.id) { choice in
                switch choice {
                case .automatic: selection = nil
                case let .source(id): selection = id
                }
                showsVersions = false
            }
        }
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

private struct TVMediaVersionChoice: Identifiable {
    enum ID: Hashable { case automatic, source(String) }
    let id: ID
    let name: String
    let details: String?
}

private struct JellyfinTVMediaVersionSheet: View {
    let choices: [TVMediaVersionChoice]
    let selected: TVMediaVersionChoice.ID
    let select: (TVMediaVersionChoice.ID) -> Void

    private var choicesInDisplayOrder: [TVMediaVersionChoice] {
        guard let active = choices.first(where: { $0.id == selected }) else { return choices }
        // Apple TV enters the list at its first row. Keep the current edition within immediate reach.
        return [active] + choices.filter { $0.id != selected }
    }

    var body: some View {
        NavigationStack {
            List(choicesInDisplayOrder) { choice in
                row(choice)
            }
            .navigationTitle("Select Version")
        }
    }

    private func row(_ choice: TVMediaVersionChoice) -> some View {
        Button {
            select(choice.id)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(choice.name)
                    if let details = choice.details {
                        Text(details).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if choice.id == selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice.name)
        .accessibilityValue(choice.details ?? "")
        .accessibilityAddTraits(choice.id == selected ? .isSelected : [])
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
