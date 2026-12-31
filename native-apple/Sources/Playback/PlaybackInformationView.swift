import SwiftUI

struct PlaybackInformationView: View {
    @Environment(\.dismiss) private var dismiss
    let session: NativePlayerSession

    struct LiveScope {
        struct Identity: Equatable {
            let viewer: ServerSession
            let channelID: String
            let itemID: ObjectIdentifier
        }

        struct Snapshot {
            let scope: Identity
            let channel: String
            var program: LiveTVProgram?

            var programme: String? {
                guard let program, program.isAiring(at: .now) else { return nil }
                return LiveScope.nonempty(program.name)
            }
        }

        let identity: Identity
        let authorized: () -> Bool

        @MainActor
        func observe(_ publish: (Snapshot?) -> Void) async {
            let client = LiveTVClient(session: identity.viewer)
            var current: Snapshot?
            do {
                while !Task.isCancelled, authorized() {
                    if let program = current?.program, !program.isAiring(at: .now) {
                        current?.program = nil
                        publish(current)
                    }
                    let matching = try await client.channels(cachePolicy: .reloadIgnoringLocalCacheData, includeUserData: false)
                        .filter { $0.id == identity.channelID }
                    try Task.checkCancellation()
                    guard authorized() else { return }
                    guard matching.count == 1, let channel = matching.first, let name = Self.nonempty(channel.name) else {
                        publish(nil)
                        return
                    }
                    let schedule = LiveTVOnNowSchedule(programs: channel.currentProgram.map { [$0] } ?? [],
                                                       channelID: channel.id, at: .now)
                    let nameAndNumber = [Self.nonempty(channel.channelNumber), name].compactMap { $0 }.joined(separator: " ")
                    current = Snapshot(scope: identity, channel: nameAndNumber, program: schedule.current)
                    publish(current)
                    try await Task.sleep(for: .seconds(max(1, schedule.refreshDate.timeIntervalSinceNow)))
                }
            } catch {
                if !Task.isCancelled, authorized() { publish(nil) }
            }
        }

        private static func nonempty(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
    }

    var liveScope: LiveScope? = nil
    @State private var liveDetails: LiveScope.Snapshot? = nil

    private var currentLiveDetails: LiveScope.Snapshot? {
        guard let liveScope, liveScope.authorized(), liveDetails?.scope == liveScope.identity else { return nil }
        return liveDetails
    }

    private var isJellyfin: Bool { session.request.serverKind == .jellyfin }

    var isTVContentTab = false

    var body: some View {
        if isTVContentTab {
            if let information = session.playbackInformation {
                Form { informationSections(information) }
                #if os(tvOS)
                    .focusSection()
                #endif
            }
        } else {
            NavigationStack {
                if let information = session.playbackInformation {
                    Form { informationSections(information) }
                        .navigationTitle("Playback Info")
                        .task(id: liveScope?.identity) { await loadLiveDetails() }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { dismiss() }
                            }
                        }
                }
            }
        }
    }

    @ViewBuilder
    private func informationSections(_ information: PlaybackInformation) -> some View {
        #if os(iOS)
        let active = session.activeJellyfinHLSInfoTracks(information)
        #elseif os(tvOS)
        let active: (audio: Int?, subtitle: Int?) = isTVContentTab ? session.activeJellyfinHLSInfoTracks(information) : (nil, nil)
        #else
        let active: (audio: Int?, subtitle: Int?) = (nil, nil)
        #endif
        Section("Playback") {
            let live = currentLiveDetails
            row("Channel", live?.channel, id: "channel")
            row(LocalizedStringKey("Program"), live?.programme, id: "program")
            row("Method", information.displayedMethod(for: session.request.serverKind), id: "method")
            row("Container", information.container, id: "container")
            row("Source Bitrate", bitrate(information.bitRate), id: "sourceBitrate")
            row("File Size", information.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
                id: "fileSize")
        }

        if let video = information.sourceVideo {
            Section("Video") {
                row("Codec", video.codec, id: "videoCodec")
                row("Profile", video.profile, id: "videoProfile")
                row("Resolution", video.resolution, id: "videoResolution")
                row("Frame Rate", video.frameRate.map { "\($0.formatted(.number.precision(.fractionLength(0...3)))) fps" },
                    id: "frameRate")
                row("Dynamic Range", video.range, id: "dynamicRange")
            }
        }

        if !information.sourceAudio.isEmpty {
            Section("Audio") {
                ForEach(information.sourceAudio) { track in
                    trackRow(track, selected: track.id == active.audio)
                }
            }
        }

        if !information.subtitles.isEmpty {
            Section("Subtitles") {
                ForEach(information.subtitles) { track in
                    trackRow(track, selected: track.id == active.subtitle)
                }
            }
        }

        if isJellyfin, information.deliveredVideo != nil || information.deliveredAudio != nil {
            deliveredOutput(information)
        }

        if let output = information.output {
            requestedOutput(output, information: information)
        }

        if !information.transcodeReasons.isEmpty {
            Section {
                ForEach(information.transcodeReasons, id: \.self) { reason in
                    Text(verbatim: reason)
                }
            } header: {
                if isJellyfin { Text("Stream Reasons") } else { Text("Transcode Reasons") }
            }
        }
    }

    private func loadLiveDetails() async {
        guard !Task.isCancelled else { return }
        liveDetails = nil
        await liveScope?.observe { liveDetails = $0 }
    }

    private func deliveredOutput(_ information: PlaybackInformation) -> some View {
        Section("Delivered Stream") {
            row("Video Codec", deliveredCodec(information.deliveredVideo?.codec, source: information.convertedVideoSourceCodec),
                id: "observedVideoCodec")
            row("Audio Codec", deliveredCodec(information.deliveredAudio?.codec, source: information.convertedAudioSourceCodec),
                id: "observedAudioCodec")
            row("Audio Channels", deliveredChannels(information.deliveredAudio?.channels, source: information.convertedAudioSourceChannels),
                id: "observedAudioChannels")
        }
    }

    private func deliveredCodec(_ codec: String?, source: String?) -> String? {
        guard let codec, let source else { return codec }
        return String(localized: "\(codec) (from \(source))")
    }

    private func deliveredChannels(_ channels: Int?, source: Int?) -> String? {
        guard let channels else { return nil }
        if let source { return String(localized: "\(channels) channels (from \(source))") }
        return String(localized: "\(channels) channels")
    }

    private func requestedOutput(_ output: PlaybackInformation.TranscodeOutput, information: PlaybackInformation) -> some View {
        let title: LocalizedStringKey = isJellyfin ? "Requested Output" : "Requested Transcode Output"
        let videoCodec: LocalizedStringKey = isJellyfin ? "Offered Video Codecs" : "Video Codec"
        let audioCodec: LocalizedStringKey = isJellyfin ? "Offered Audio Codecs" : "Audio Codec"
        return Section(title) {
            if !isJellyfin || information.jellyfinVideoRequest != .copy {
                row(videoCodec, output.videoCodec, id: "outputVideoCodec")
            }
            if !isJellyfin || information.jellyfinAudioRequest != .copy {
                row(audioCodec, output.audioCodec, id: "outputAudioCodec")
            }
            row("Video Bitrate", bitrate(output.videoBitRate), id: "outputVideoBitrate")
            row("Audio Bitrate", bitrate(output.audioBitRate), id: "outputAudioBitrate")
            if isJellyfin {
                row("Video Processing", processingRequest(information.jellyfinVideoRequest), id: "requestedVideoProcessing")
                row("Audio Processing", processingRequest(information.jellyfinAudioRequest), id: "requestedAudioProcessing")
            }
        }
    }

    private func processingRequest(_ request: PlaybackInformation.ProcessingRequest?) -> String? {
        switch request {
        case .copy: String(localized: "Stream copy requested")
        case .encode: String(localized: "Encoding requested")
        case nil: nil
        }
    }

    @ViewBuilder
    private func row(_ title: LocalizedStringKey, _ value: String?, id: String) -> some View {
        if let value {
            LabeledContent(title) { Text(verbatim: value) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(title))
                .accessibilityValue(Text(verbatim: value))
                .accessibilityIdentifier("playback.information.\(id)")
                #if os(tvOS)
                .focusable(isTVContentTab || (isJellyfin && session.request.isLive))
                #endif
        }
    }

    @ViewBuilder
    private func trackRow(_ track: PlaybackInformation.Track, selected: Bool) -> some View {
        let language = track.language.map { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }
        let channels = track.channels.map { String(localized: "\($0) channels") }
        let forced = track.isForced ? String(localized: "Forced") : nil
        let selectedSubtitleTitle = selected && track.kind == .subtitle ? track.displayTitle : nil
        let title = selectedSubtitleTitle ?? track.title ?? track.codec ?? String(localized: "Track \(track.id)")
        let details = selectedSubtitleTitle == nil
            ? [track.title == nil ? nil : track.codec, language, channels, forced].compactMap { $0 } : []
        let content = VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
            if !details.isEmpty {
                Text(verbatim: details.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        if selected {
            HStack(spacing: 12) {
                content
                Spacer(minLength: 0)
                Label("Selected", systemImage: "checkmark")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.tint)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: ([title] + details).joined(separator: ", ")))
            .accessibilityValue(Text("Selected"))
            .accessibilityIdentifier(track.kind == .audio ? "playback.information.activeAudio" : "playback.information.activeSubtitle")
            #if os(tvOS)
            .focusable(isTVContentTab)
            #endif
        } else {
            content
            #if os(tvOS)
                .focusable(isTVContentTab || (isJellyfin && session.request.isLive))
            #endif
        }
    }

    private func bitrate(_ value: Int?) -> String? {
        guard let value else { return nil }
        let useMegabits = value >= 1_000_000
        let display = Double(value) / (useMegabits ? 1_000_000 : 1_000)
        let number = display.formatted(.number.precision(.fractionLength(0...2)))
        return "\(number) \(useMegabits ? "Mbps" : "kbps")"
    }
}

#if os(iOS)
struct IPhoneLiveTVOnNowHeader: View {
    let channel: String
    let programme: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: channel)
                .font(.headline)
                .lineLimit(1)
                .accessibilityIdentifier("playback.liveOnNow.channel")
            if let programme {
                Text(verbatim: programme)
                    .font(.subheadline)
                    .lineLimit(1)
                    .accessibilityIdentifier("playback.liveOnNow.programme")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(false)
    }
}
#endif
