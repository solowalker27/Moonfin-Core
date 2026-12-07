import AVFoundation
import Foundation

struct PlaybackInformation {
    let methodTitle: String
    let container: String?
    let bitRate: Int?
    let size: Int64?
    let transcodeReasons: [String]
    let output: TranscodeOutput?
    private let isTranscoding: Bool
    private let jellyfinRouteRequiresEncoding: Bool
    private var tracks: [Track]

    var video: Track? { tracks.first { $0.kind == .video } }
    var audio: [Track] { tracks.filter { $0.kind == .audio } }
    var subtitles: [Track] { tracks.filter { $0.kind == .subtitle } }
    var usesHDRCaptionProfile: Bool { CaptionProfiles.isHDR(range: video?.range, isTranscoding: isTranscoding) }

    init(method: String, streamURL: URL? = nil, source: Source? = nil, localURL: URL? = nil) {
        isTranscoding = method == "Transcode"
        methodTitle = switch method {
        case "DirectPlay": "Direct Play"
        case "DirectStream": "Direct Stream"
        case "Transcode": "Transcoding"
        default: method
        }
        container = source?.container?.uppercased() ?? Self.nonempty(localURL?.pathExtension)?.uppercased()
        bitRate = source?.bitRate
        size = source?.size
        tracks = source?.tracks ?? []

        let query = streamURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        jellyfinRouteRequiresEncoding = isTranscoding && Self.jellyfinRequiresEncoding(
            route: streamURL, query: query, inputTracks: source?.tracks ?? []
        )
        if isTranscoding {
            let rawReasons = query.first { $0.name.caseInsensitiveCompare("TranscodeReasons") == .orderedSame }?.value
            transcodeReasons = Self.reasons(rawReasons)
            output = TranscodeOutput(query: query)
        } else {
            transcodeReasons = []
            output = nil
        }
    }

    func displayedMethod(for provider: ServerKind?) -> String {
        // Jellyfin can copy streams through TranscodingUrl. Codec lists describe the requested output.
        if provider == .jellyfin, isTranscoding, !jellyfinRouteRequiresEncoding {
            return String(localized: "Server Stream")
        }
        return methodTitle
    }

    private static func jellyfinRequiresEncoding(route: URL?, query: [URLQueryItem], inputTracks: [Track]) -> Bool {
        guard let components = route?.pathComponents.suffix(3), components.count == 3,
              let group = components.first?.lowercased(), group == "videos" || group == "audio",
              let endpoint = components.last?.lowercased(),
              endpoint == "master.m3u8" || endpoint == "main.m3u8" || endpoint == "stream" || endpoint.hasPrefix("stream.") else {
            return false
        }

        func values(_ name: String) -> [URLQueryItem] {
            query.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        func uniqueValue(_ name: String) -> String? {
            let matches = values(name)
            return matches.count == 1 ? nonempty(matches.first?.value) : nil
        }
        let staticValues = values("Static")
        guard staticValues.isEmpty || uniqueValue("Static")?.lowercased() == "false" else { return false }

        func disablesCopy(of stream: String) -> Bool {
            guard uniqueValue("Allow\(stream)StreamCopy")?.lowercased() == "false",
                  let offered = uniqueValue("\(stream)Codec") else { return false }
            return offered.split(separator: ",", omittingEmptySubsequences: false).allSatisfy { component in
                guard let codec = nonempty(String(component)), codec.caseInsensitiveCompare("copy") != .orderedSame else {
                    return false
                }
                return codec.range(of: #"^[A-Za-z0-9_-]{1,32}$"#, options: .regularExpression) != nil
            }
        }

        func selectsTrack(_ kind: Track.Kind, indexParameter: String) -> Bool {
            guard !values(indexParameter).isEmpty else { return inputTracks.contains { $0.kind == kind } }
            guard let index = uniqueValue(indexParameter).flatMap(Int.init) else { return false }
            return inputTracks.contains { $0.kind == kind && $0.id == index }
        }

        let requiresVideoEncoding = group == "videos"
            && selectsTrack(.video, indexParameter: "VideoStreamIndex") && disablesCopy(of: "Video")
        let requiresAudioEncoding = selectsTrack(.audio, indexParameter: "AudioStreamIndex") && disablesCopy(of: "Audio")
        return requiresVideoEncoding || requiresAudioEncoding
    }

    func addingAssetTracks(_ asset: AVAsset, includeVideo: Bool = true) async -> Self {
        // The server has the authoritative tracks for most remote sources.
        let needsVideo = includeVideo && video == nil
        let needsAudio = audio.isEmpty
        guard needsVideo || needsAudio, let available = try? await asset.load(.tracks) else { return self }
        var information = self
        for (index, track) in available.enumerated() {
            let formats: [CMFormatDescription]?
            if track.mediaType == .video && needsVideo {
                formats = try? await track.load(.formatDescriptions)
                let resolution = try? await track.load(.naturalSize)
                let frameRate = try? await track.load(.nominalFrameRate)
                let characteristics = try? await track.load(.mediaCharacteristics)
                information.tracks.append(Track(
                    id: index, kind: .video, codec: formats?.first.flatMap(Self.assetCodec),
                    width: resolution.flatMap { Int(exactly: $0.width.rounded()) },
                    height: resolution.flatMap { Int(exactly: $0.height.rounded()) },
                    frameRate: frameRate.map(Double.init),
                    range: characteristics?.contains(.containsHDRVideo) == true ? "HDR" : nil
                ))
            } else if track.mediaType == .audio && needsAudio {
                formats = try? await track.load(.formatDescriptions)
                let channels = formats?.first.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee.mChannelsPerFrame
                information.tracks.append(Track(
                    id: index, kind: .audio, codec: formats?.first.flatMap(Self.assetCodec), channels: channels.map(Int.init)
                ))
            }
        }
        return information
    }

    private static func assetCodec(_ description: CMFormatDescription) -> String? {
        let value = CMFormatDescriptionGetMediaSubType(description)
        guard value != 0 else { return nil }
        let fourCC = withUnsafeBytes(of: value.bigEndian) { String(decoding: $0, as: UTF8.self) }
        return codecTitle(fourCC)
    }

    fileprivate static func codecTitle(_ codec: String) -> String {
        switch codec.lowercased() {
        case "h264", "avc", "avc1", "avc3": "H.264"
        case "h265", "hevc", "hvc1", "hev1": "HEVC"
        case "dvh1", "dvhe": "Dolby Vision"
        case "av01", "av1": "AV1"
        case "mp4a", "aac": "AAC"
        case "truehd": "Dolby TrueHD"
        case "eac3", "ec-3": "Dolby Digital Plus"
        case "ac3", "ac-3": "Dolby Digital"
        case "srt", "subrip": "SubRip"
        case "vtt", "webvtt": "WebVTT"
        case "pgs", "pgssub", "hdmv_pgs_subtitle": "PGS"
        default: codec.uppercased()
        }
    }

    fileprivate static func nonempty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func reasons(_ value: String?) -> [String] {
        let known = [
            "containerbitrateexceedslimit": "Source bitrate exceeds the limit",
            "containernotsupported": "Container is unsupported",
            "videocodecnotsupported": "Video codec is unsupported",
            "audiocodecnotsupported": "Audio codec is unsupported",
            "subtitlecodecnotsupported": "Subtitle codec is unsupported",
            "videoresolutionnotsupported": "Video resolution is unsupported",
            "audioprofilenotsupported": "Audio profile is unsupported",
            "videoprofilenotsupported": "Video profile is unsupported",
            "directplayerror": "Direct playback failed"
        ]
        var seen = Set<String>()
        return (value ?? "").split(separator: ",").compactMap { entry in
            guard let reason = nonempty(String(entry)),
                  reason.range(of: #"^[A-Za-z][A-Za-z0-9]{0,63}$"#, options: .regularExpression) != nil,
                  seen.insert(reason.lowercased()).inserted else { return nil }
            return known[reason.lowercased()]
                ?? reason.replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
        }
    }

    struct TranscodeOutput {
        let videoCodec: String?
        let audioCodec: String?
        let videoBitRate: Int?
        let audioBitRate: Int?

        fileprivate init?(query: [URLQueryItem]) {
            func value(_ key: String) -> String? {
                PlaybackInformation.nonempty(query.first { $0.name.caseInsensitiveCompare(key) == .orderedSame }?.value)
            }
            func codecs(_ key: String) -> String? {
                let codecs = (value(key) ?? "").split(separator: ",").compactMap { component -> String? in
                    guard let codec = PlaybackInformation.nonempty(String(component)),
                          codec.range(of: #"^[A-Za-z0-9_-]{1,32}$"#, options: .regularExpression) != nil else { return nil }
                    return PlaybackInformation.codecTitle(codec)
                }
                return codecs.isEmpty ? nil : codecs.joined(separator: ", ")
            }
            videoCodec = codecs("VideoCodec")
            audioCodec = codecs("AudioCodec")
            videoBitRate = value("VideoBitrate").flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
            audioBitRate = value("AudioBitrate").flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
            guard videoCodec != nil || audioCodec != nil || videoBitRate != nil || audioBitRate != nil else { return nil }
        }
    }

    struct Source: Decodable, Hashable, Sendable {
        let container: String?
        let bitRate: Int?
        let size: Int64?
        let tracks: [Track]

        enum CodingKeys: String, CodingKey {
            case container = "Container", bitRate = "Bitrate", size = "Size", tracks = "MediaStreams"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            container = PlaybackInformation.nonempty(try? fields.decode(String.self, forKey: .container))
            bitRate = (try? fields.decode(Int.self, forKey: .bitRate)).flatMap { $0 > 0 ? $0 : nil }
            size = (try? fields.decode(Int64.self, forKey: .size)).flatMap { $0 > 0 ? $0 : nil }
            tracks = (try? fields.decode(MediaStreams.self, forKey: .tracks))?.tracks ?? []
        }
    }

    struct MediaStreams: Decodable, Hashable, Sendable {
        let tracks: [Track]

        init(from decoder: Decoder) throws {
            let entries = (try? decoder.singleValueContainer().decode([TrackEntry].self)) ?? []
            tracks = entries.compactMap(\.track)
        }

        private struct TrackEntry: Decodable {
            let track: Track?
            init(from decoder: Decoder) throws { track = try? Track(from: decoder) }
        }
    }

    struct Track: Identifiable, Decodable, Hashable, Sendable {
        enum Kind: String, Sendable { case video, audio, subtitle }

        let id: Int
        let kind: Kind
        var codec: String?
        var title: String?
        var displayTitle: String?
        var language: String?
        var profile: String?
        var width: Int?
        var height: Int?
        var frameRate: Double?
        var range: String?
        var channels: Int?
        var channelLayout: String?
        var isForced = false

        var resolution: String? {
            guard let width, let height, width > 0, height > 0 else { return nil }
            return "\(width) × \(height)"
        }

        fileprivate init(id: Int, kind: Kind, codec: String?, width: Int? = nil, height: Int? = nil,
                         frameRate: Double? = nil, range: String? = nil, channels: Int? = nil) {
            self.id = id
            self.kind = kind
            self.codec = codec
            self.width = width
            self.height = height
            self.frameRate = frameRate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            self.range = range
            self.channels = channels.flatMap { $0 > 0 ? $0 : nil }
        }

        enum CodingKeys: String, CodingKey {
            case type = "Type", index = "Index", codec = "Codec", title = "Title", displayTitle = "DisplayTitle"
            case language = "Language", profile = "Profile"
            case width = "Width", height = "Height", frameRate = "RealFrameRate", averageFrameRate = "AverageFrameRate"
            case range = "VideoRange", rangeType = "VideoRangeType", channels = "Channels", channelLayout = "ChannelLayout"
            case isForced = "IsForced"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            let type = try fields.decode(String.self, forKey: .type)
            guard let kind = Kind(rawValue: type.lowercased()) else {
                throw DecodingError.dataCorruptedError(forKey: .type, in: fields, debugDescription: "Unknown stream type")
            }
            let index = try fields.decode(Int.self, forKey: .index)
            guard index >= 0 else {
                throw DecodingError.dataCorruptedError(forKey: .index, in: fields, debugDescription: "Invalid stream index")
            }
            func name(_ key: CodingKeys) -> String? {
                PlaybackInformation.nonempty(try? fields.decode(String.self, forKey: key))
            }
            self.init(
                id: index, kind: kind, codec: name(.codec).map(PlaybackInformation.codecTitle),
                width: try? fields.decode(Int.self, forKey: .width), height: try? fields.decode(Int.self, forKey: .height),
                frameRate: (try? fields.decode(Double.self, forKey: .frameRate)) ?? (try? fields.decode(Double.self, forKey: .averageFrameRate)),
                channels: try? fields.decode(Int.self, forKey: .channels)
            )
            title = name(.title)
            displayTitle = name(.displayTitle)
            language = name(.language)
            profile = name(.profile)
            range = name(.rangeType) ?? name(.range)
            channelLayout = name(.channelLayout)
            isForced = (try? fields.decode(Bool.self, forKey: .isForced)) ?? false
        }
    }
}
