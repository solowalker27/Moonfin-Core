import SwiftUI

struct PlaybackInformationView: View {
    @Environment(\.dismiss) private var dismiss
    let session: NativePlayerSession

    private var isJellyfin: Bool { session.request.serverKind == .jellyfin }

    var body: some View {
        NavigationStack {
            if let information = session.playbackInformation {
                Form {
                    Section("Playback") {
                        row("Method", information.displayedMethod(for: session.request.serverKind), id: "method")
                        row("Container", information.container, id: "container")
                        row("Source Bitrate", bitrate(information.bitRate), id: "sourceBitrate")
                        row("File Size", information.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
                            id: "fileSize")
                    }

                    if let video = information.video {
                        Section("Video") {
                            row("Codec", video.codec, id: "videoCodec")
                            row("Profile", video.profile, id: "videoProfile")
                            row("Resolution", video.resolution, id: "videoResolution")
                            row("Frame Rate", video.frameRate.map { "\($0.formatted(.number.precision(.fractionLength(0...3)))) fps" },
                                id: "frameRate")
                            row("Dynamic Range", video.range, id: "dynamicRange")
                        }
                    }

                    if !information.audio.isEmpty {
                        Section("Audio") {
                            ForEach(information.audio) { track in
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

                    if let output = information.output {
                        requestedOutput(output)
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
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
        }
    }

    private func requestedOutput(_ output: PlaybackInformation.TranscodeOutput) -> some View {
        let title: LocalizedStringKey = isJellyfin ? "Requested Output" : "Requested Transcode Output"
        let videoCodec: LocalizedStringKey = isJellyfin ? "Offered Video Codecs" : "Video Codec"
        let audioCodec: LocalizedStringKey = isJellyfin ? "Offered Audio Codecs" : "Audio Codec"
        return Section(title) {
            row(videoCodec, output.videoCodec, id: "outputVideoCodec")
            row(audioCodec, output.audioCodec, id: "outputAudioCodec")
            row("Video Bitrate", bitrate(output.videoBitRate), id: "outputVideoBitrate")
            row("Audio Bitrate", bitrate(output.audioBitRate), id: "outputAudioBitrate")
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
    }

    private func bitrate(_ value: Int?) -> String? {
        guard let value else { return nil }
        let useMegabits = value >= 1_000_000
        let display = Double(value) / (useMegabits ? 1_000_000 : 1_000)
        let number = display.formatted(.number.precision(.fractionLength(0...2)))
        return "\(number) \(useMegabits ? "Mbps" : "kbps")"
    }
}
