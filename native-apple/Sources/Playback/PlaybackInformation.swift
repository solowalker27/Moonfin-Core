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
    let jellyfinVideoRequest: ProcessingRequest?
    let jellyfinAudioRequest: ProcessingRequest?
    private let jellyfinSourceVideo: Track?
    private let jellyfinSourceAudio: Track?
    private let jellyfinProgressiveRoute: Bool
    private(set) var deliveredVideo: Track?
    private(set) var deliveredAudio: Track?
    private var tracks: [Track]
    private let unindexedLiveTracks: [Track]

    enum ProcessingRequest { case copy, encode }

    var video: Track? { tracks.first { $0.kind == .video } }
    var audio: [Track] { tracks.filter { $0.kind == .audio } }
    var subtitles: [Track] { tracks.filter { $0.kind == .subtitle } }
    var sourceVideo: Track? { video ?? unindexedLiveTracks.first { $0.kind == .video } }
    var sourceAudio: [Track] { audio + unindexedLiveTracks.filter { $0.kind == .audio } }
    #if os(tvOS)
    var negotiatedJellyfinAudio: Track? { jellyfinSourceAudio }
    #endif
    var usesHDRCaptionProfile: Bool { CaptionProfiles.isHDR(range: video?.range, isTranscoding: isTranscoding) }

    var convertedVideoSourceCodec: String? {
        Self.changedSourceCodec(jellyfinSourceVideo?.codec, delivered: deliveredVideo?.codec)
    }
    var convertedAudioSourceCodec: String? {
        Self.changedSourceCodec(jellyfinSourceAudio?.codec, delivered: deliveredAudio?.codec)
    }
    var convertedAudioSourceChannels: Int? {
        guard let channels = jellyfinSourceAudio?.channels, let delivered = deliveredAudio?.channels,
              channels > 0, delivered > 0, channels != delivered else { return nil }
        return channels
    }

    init(method: String, streamURL: URL? = nil, source: Source? = nil, localURL: URL? = nil,
         sourceID: String? = nil, playSessionID: String? = nil) {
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
        let inputTracks = source?.tracks ?? []
        tracks = inputTracks
        unindexedLiveTracks = source?.unindexedLiveTracks ?? []

        let query = streamURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        let jellyfinRoute = isTranscoding
            ? JellyfinRoute(url: streamURL, query: query, sourceID: sourceID, playSessionID: playSessionID) : nil
        jellyfinProgressiveRoute = jellyfinRoute?.isProgressive == true
        jellyfinVideoRequest = jellyfinRoute?.processingRequest(for: .video, tracks: inputTracks)
        jellyfinAudioRequest = jellyfinRoute?.processingRequest(for: .audio, tracks: inputTracks)
        jellyfinSourceVideo = jellyfinRoute?.selectedTrack(.video, tracks: inputTracks)
        jellyfinSourceAudio = jellyfinRoute?.selectedTrack(.audio, tracks: inputTracks)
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
        if provider == .jellyfin, isTranscoding {
            // The prepared Jellyfin route can copy streams. Only delivered format changes confirm encoding.
            if convertedVideoSourceCodec != nil || convertedAudioSourceCodec != nil || convertedAudioSourceChannels != nil {
                return methodTitle
            }
            if jellyfinVideoRequest == .encode || jellyfinAudioRequest == .encode {
                return String(localized: "Transcoding Requested")
            }
            return String(localized: "Server Stream")
        }
        return methodTitle
    }

    private struct JellyfinRoute {
        let isVideo: Bool
        let isProgressive: Bool
        let query: [URLQueryItem]

        init?(url: URL?, query: [URLQueryItem], sourceID: String?, playSessionID: String?) {
            guard let components = url?.pathComponents.suffix(3), components.count == 3,
                  let group = components.first?.lowercased(), group == "videos" || group == "audio",
                  let endpoint = components.last?.lowercased(),
                  endpoint == "master.m3u8" || endpoint == "main.m3u8" || endpoint == "stream" || endpoint.hasPrefix("stream.") else {
                return nil
            }
            self.query = query
            isVideo = group == "videos"
            isProgressive = ["stream.mp4", "stream.m4v", "stream.mov", "stream.m4a", "stream.mp3"].contains(endpoint)
            let staticValues = values("Static")
            // Jellyfin also accepts a positional Params value that can override named query items.
            guard staticValues.isEmpty || uniqueValue("Static")?.lowercased() == "false",
                  values("Params").isEmpty else { return nil }
            if let sourceID, uniqueValue("MediaSourceId")?.caseInsensitiveCompare(sourceID) != .orderedSame { return nil }
            if let playSessionID, uniqueValue("PlaySessionId") != playSessionID { return nil }
        }

        func processingRequest(for kind: Track.Kind, tracks: [Track]) -> ProcessingRequest? {
            guard kind != .video || isVideo else { return nil }
            let name = kind == .video ? "Video" : "Audio"
            guard let offered = uniqueValue("\(name)Codec"),
                  !matchingTracks(kind, tracks: tracks).isEmpty else { return nil }
            let allow = "Allow\(name)StreamCopy"
            let setting = uniqueValue(allow)?.lowercased()
            if offered.lowercased() == "copy", values(allow).isEmpty || setting == "true" { return .copy }
            guard setting == "false", offered.split(separator: ",", omittingEmptySubsequences: false).allSatisfy({ component in
                guard let codec = nonempty(String(component)), codec.lowercased() != "copy" else { return false }
                return codec.range(of: #"^[A-Za-z0-9_-]{1,32}$"#, options: .regularExpression) != nil
            }) else { return nil }
            return .encode
        }

        func selectedTrack(_ kind: Track.Kind, tracks: [Track]) -> Track? {
            guard kind != .video || isVideo else { return nil }
            let matches = matchingTracks(kind, tracks: tracks)
            return matches.count == 1 ? matches.first : nil
        }

        private func matchingTracks(_ kind: Track.Kind, tracks: [Track]) -> [Track] {
            let matchingKind = tracks.filter { $0.kind == kind }
            let index = kind == .video ? "VideoStreamIndex" : "AudioStreamIndex"
            guard !values(index).isEmpty else { return matchingKind }
            guard let selection = uniqueValue(index).flatMap(Int.init) else { return [] }
            return matchingKind.filter { $0.id == selection }
        }

        private func values(_ name: String) -> [URLQueryItem] {
            query.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }

        private func uniqueValue(_ name: String) -> String? {
            let matches = values(name)
            return matches.count == 1 ? nonempty(matches.first?.value) : nil
        }
    }

    private static func changedSourceCodec(_ source: String?, delivered: String?) -> String? {
        // Unknown FourCCs and layered Dolby Vision labels do not establish a codec change.
        let comparable = ["H.264", "HEVC", "AV1", "VP8", "VP9", "AAC", "Dolby TrueHD", "Dolby Digital Plus",
                          "Dolby Digital", "ALAC", "FLAC", "MP3", "OPUS", "DTS", "VORBIS"]
        guard let source, let delivered, source != delivered, comparable.contains(source), comparable.contains(delivered) else { return nil }
        return source
    }

    func addingAssetTracks(_ asset: AVAsset, includeVideo: Bool = true, observesJellyfinDelivery: Bool = false) async -> Self {
        let needsVideo = includeVideo && video == nil
        let needsAudio = audio.isEmpty
        // A progressive asset has one rendition. HLS assets may advertise multiple unselected variants.
        let observesDelivery = observesJellyfinDelivery && jellyfinProgressiveRoute
        guard needsVideo || needsAudio || observesDelivery, let available = try? await asset.load(.tracks) else { return self }
        let singleVideo = observesDelivery && available.filter { $0.mediaType == .video }.count == 1
        let singleAudio = observesDelivery && available.filter { $0.mediaType == .audio }.count == 1
        var information = self
        for (index, track) in available.enumerated() {
            if track.mediaType == .video && includeVideo && (needsVideo || singleVideo) {
                let formats = (try? await track.load(.formatDescriptions)) ?? []
                let resolution = try? await track.load(.naturalSize)
                let frameRate = try? await track.load(.nominalFrameRate)
                let characteristics = try? await track.load(.mediaCharacteristics)
                let actual = Track(
                    id: index, kind: .video, codec: Self.uniqueFormatValue(formats, using: Self.assetCodec),
                    width: resolution.flatMap { Int(exactly: $0.width.rounded()) },
                    height: resolution.flatMap { Int(exactly: $0.height.rounded()) },
                    frameRate: frameRate.map(Double.init),
                    range: characteristics?.contains(.containsHDRVideo) == true ? "HDR" : nil
                )
                if needsVideo { information.tracks.append(actual) }
                if singleVideo, actual.codec != nil { information.deliveredVideo = actual }
            } else if track.mediaType == .audio && (needsAudio || singleAudio) {
                let formats = (try? await track.load(.formatDescriptions)) ?? []
                let channels = Self.uniqueFormatValue(formats) { format in
                    CMAudioFormatDescriptionGetStreamBasicDescription(format).map { Int($0.pointee.mChannelsPerFrame) }
                }
                let actual = Track(id: index, kind: .audio, codec: Self.uniqueFormatValue(formats, using: Self.assetCodec), channels: channels)
                if needsAudio { information.tracks.append(actual) }
                if singleAudio, actual.codec != nil || actual.channels != nil { information.deliveredAudio = actual }
            }
        }
        return information
    }

    private static func uniqueFormatValue<Value: Equatable>(_ formats: [CMFormatDescription],
                                                              using value: (CMFormatDescription) -> Value?) -> Value? {
        guard let first = formats.first.flatMap(value), formats.allSatisfy({ value($0) == first }) else { return nil }
        return first
    }

    private static func assetCodec(_ description: CMFormatDescription) -> String? {
        let value = CMFormatDescriptionGetMediaSubType(description)
        guard value != 0 else { return nil }
        let fourCC = withUnsafeBytes(of: value.bigEndian) { String(decoding: $0, as: UTF8.self) }
        guard let codec = nonempty(fourCC),
              codec.range(of: #"^[A-Za-z0-9._-]{2,4}$"#, options: .regularExpression) != nil else { return nil }
        return codecTitle(codec)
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
        case "vp08", "vp8": "VP8"
        case "vp09", "vp9": "VP9"
        case "mp3", ".mp3": "MP3"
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
        fileprivate let unindexedLiveTracks: [Track]

        enum CodingKeys: String, CodingKey {
            case container = "Container", bitRate = "Bitrate", size = "Size", tracks = "MediaStreams"
            case isInfiniteStream = "IsInfiniteStream", liveStreamID = "LiveStreamId"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            container = PlaybackInformation.nonempty(try? fields.decode(String.self, forKey: .container))
            bitRate = (try? fields.decode(Int.self, forKey: .bitRate)).flatMap { $0 > 0 ? $0 : nil }
            size = (try? fields.decode(Int64.self, forKey: .size)).flatMap { $0 > 0 ? $0 : nil }
            let isOpenTuner = (try? fields.decode(Bool.self, forKey: .isInfiniteStream)) == true
                && PlaybackInformation.nonempty(try? fields.decode(String.self, forKey: .liveStreamID)) != nil
            let streams = (try? fields.superDecoder(forKey: .tracks)).flatMap {
                try? MediaStreams(from: $0, includesUnindexedLiveTracks: isOpenTuner)
            }
            tracks = streams?.tracks ?? []
            unindexedLiveTracks = streams?.unindexedLiveTracks ?? []
        }
    }

    struct MediaStreams: Decodable, Hashable, Sendable {
        let tracks: [Track]
        fileprivate let unindexedLiveTracks: [Track]

        init(from decoder: Decoder) throws {
            try self.init(from: decoder, includesUnindexedLiveTracks: false)
        }

        fileprivate init(from decoder: Decoder, includesUnindexedLiveTracks: Bool) throws {
            guard var entries = try? decoder.unkeyedContainer() else {
                tracks = []
                unindexedLiveTracks = []
                return
            }
            var tracks: [Track] = []
            var unindexedLiveTracks: [Track] = []
            while !entries.isAtEnd {
                // Stock Jellyfin uses -1 for source descriptions without a selectable stream index.
                let displayID = includesUnindexedLiveTracks ? -1 - entries.currentIndex : nil
                let entry = try entries.superDecoder()
                guard let track = try? Track(from: entry, unindexedLiveDisplayID: displayID) else { continue }
                if track.id >= 0 { tracks.append(track) }
                else if track.codec != nil { unindexedLiveTracks.append(track) }
            }
            self.tracks = tracks
            self.unindexedLiveTracks = unindexedLiveTracks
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
        var isDefault = false
        var isExternal: Bool?
        var deliveryMethod: String?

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
            case isForced = "IsForced", isDefault = "IsDefault", isExternal = "IsExternal", deliveryMethod = "DeliveryMethod"
        }

        init(from decoder: Decoder) throws {
            try self.init(from: decoder, unindexedLiveDisplayID: nil)
        }

        fileprivate init(from decoder: Decoder, unindexedLiveDisplayID: Int?) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            let type = try fields.decode(String.self, forKey: .type)
            guard let kind = Kind(rawValue: type.lowercased()) else {
                throw DecodingError.dataCorruptedError(forKey: .type, in: fields, debugDescription: "Unknown stream type")
            }
            let index = try fields.decode(Int.self, forKey: .index)
            let id: Int
            if index >= 0 { id = index }
            else if index == -1, kind != .subtitle, let unindexedLiveDisplayID { id = unindexedLiveDisplayID }
            else {
                throw DecodingError.dataCorruptedError(forKey: .index, in: fields, debugDescription: "Invalid stream index")
            }
            func name(_ key: CodingKeys) -> String? {
                PlaybackInformation.nonempty(try? fields.decode(String.self, forKey: key))
            }
            self.init(
                id: id, kind: kind, codec: name(.codec).map(PlaybackInformation.codecTitle),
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
            isDefault = (try? fields.decode(Bool.self, forKey: .isDefault)) ?? false
            isExternal = try? fields.decode(Bool.self, forKey: .isExternal)
            deliveryMethod = name(.deliveryMethod)?.lowercased()
        }
    }
}
