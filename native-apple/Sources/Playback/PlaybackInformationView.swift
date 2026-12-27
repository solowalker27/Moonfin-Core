import SwiftUI

struct PlaybackInformationView: View {
    @Environment(\.dismiss) private var dismiss
    let session: NativePlayerSession

    #if os(tvOS)
    struct LiveScope {
        struct Identity: Equatable {
            let channel: TVVideoPlaybackSurface.LiveChannels
            let itemID: ObjectIdentifier
        }

        let identity: Identity
        let authorized: () -> Bool
    }

    private struct LiveDetails {
        let scope: LiveScope.Identity
        let channel: String
        var program: LiveTVProgram?
    }

    var liveScope: LiveScope? = nil
    @State private var liveDetails: LiveDetails? = nil

    private var currentLiveDetails: LiveDetails? {
        guard let liveScope, liveScope.authorized(), liveDetails?.scope == liveScope.identity else { return nil }
        return liveDetails
    }
    #endif

    private var isJellyfin: Bool { session.request.serverKind == .jellyfin }

    var body: some View {
        NavigationStack {
            if let information = session.playbackInformation {
                Form {
                    Section("Playback") {
                        #if os(tvOS)
                        let live = currentLiveDetails
                        row("Channel", live?.channel, id: "channel")
                        row(LocalizedStringKey("Program"), live?.program.flatMap { $0.isAiring(at: .now) ? nonempty($0.name) : nil }, id: "program")
                        #endif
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
                                trackRow(track)
                            }
                        }
                    }

                    if !information.subtitles.isEmpty {
                        Section("Subtitles") {
                            ForEach(information.subtitles) { track in
                                trackRow(track)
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
                .navigationTitle("Playback Info")
                #if os(tvOS)
                .task(id: liveScope?.identity) { await loadLiveDetails() }
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
        }
    }

    #if os(tvOS)
    private func loadLiveDetails() async {
        liveDetails = nil
        guard let liveScope, liveScope.authorized() else { return }
        let channel = liveScope.identity.channel
        let client = LiveTVClient(session: channel.session)
        do {
            while !Task.isCancelled, liveScope.authorized() {
                if let program = liveDetails?.program, !program.isAiring(at: .now) {
                    liveDetails?.program = nil
                }
                let matching = try await client.channels(cachePolicy: .reloadIgnoringLocalCacheData, includeUserData: false)
                    .filter { $0.id == channel.channelID }
                try Task.checkCancellation()
                guard liveScope.authorized() else { return }
                guard matching.count == 1, let selected = matching.first, let name = nonempty(selected.name) else {
                    liveDetails = nil
                    return
                }
                let schedule = LiveTVOnNowSchedule(programs: selected.currentProgram.map { [$0] } ?? [],
                                                   channelID: selected.id, at: .now)
                let title = [nonempty(selected.channelNumber), name].compactMap { $0 }.joined(separator: " ")
                liveDetails = LiveDetails(scope: liveScope.identity, channel: title, program: schedule.current)
                try await Task.sleep(for: .seconds(max(1, schedule.refreshDate.timeIntervalSinceNow)))
            }
        } catch {
            if !Task.isCancelled, liveScope.authorized() { liveDetails = nil }
        }
    }

    private func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
    #endif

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
                .focusable(isJellyfin && session.request.isLive)
                #endif
        }
    }

    private func trackRow(_ track: PlaybackInformation.Track) -> some View {
        let language = track.language.map { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }
        let channels = track.channels.map { String(localized: "\($0) channels") }
        let forced = track.isForced ? String(localized: "Forced") : nil
        let subtitle = [track.title == nil ? nil : track.codec, language, channels, forced].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: track.title ?? track.codec ?? String(localized: "Track \(track.id)"))
            if !subtitle.isEmpty {
                Text(verbatim: subtitle.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        #if os(tvOS)
        .focusable(isJellyfin && session.request.isLive)
        #endif
    }

    private func bitrate(_ value: Int?) -> String? {
        guard let value else { return nil }
        let useMegabits = value >= 1_000_000
        let display = Double(value) / (useMegabits ? 1_000_000 : 1_000)
        let number = display.formatted(.number.precision(.fractionLength(0...2)))
        return "\(number) \(useMegabits ? "Mbps" : "kbps")"
    }
}
