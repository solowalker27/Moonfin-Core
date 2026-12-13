import Foundation

struct GoogleCastMedia: Sendable {
    let url: URL
    let contentType: String
    let title: String
    let position: Double
}

struct GoogleCastPlayback {
    let media: GoogleCastMedia
    let stream: PlaybackServer.Stream
}

enum ChromecastDeviceProfile {
    static func bitrate(_ maximum: Int?) -> Int {
        guard let maximum, maximum > 0 else { return 20_000_000 }
        return min(maximum, 20_000_000)
    }

    static func make(maximum: Int?) -> [String: Any] {
        let ceiling = bitrate(maximum)
        return [
            "Name": "Moonfin Chromecast",
            "MaxStaticBitrate": ceiling,
            "MaxStreamingBitrate": ceiling,
            "MusicStreamingTranscodingBitrate": 384_000,
            "DirectPlayProfiles": [
                ["Type": "Video", "Container": "mp4,m4v", "VideoCodec": "h264", "AudioCodec": "aac,mp3"],
                ["Type": "Video", "Container": "webm", "VideoCodec": "vp8,vp9", "AudioCodec": "vorbis,opus"],
                ["Type": "Audio", "Container": "mp3,aac,m4a,m4b,flac,wav,ogg,oga,webma", "AudioCodec": "mp3,aac,flac,wav,vorbis,opus"],
            ],
            "TranscodingProfiles": [
                ["Type": "Video", "Context": "Streaming", "Container": "ts", "Protocol": "hls",
                 "VideoCodec": "h264", "AudioCodec": "aac,mp3", "CopyTimestamps": false, "MaxAudioChannels": "2"],
                ["Type": "Audio", "Context": "Streaming", "Container": "ts", "Protocol": "hls",
                 "AudioCodec": "aac", "MaxAudioChannels": "2"],
            ],
            "CodecProfiles": [["Type": "Video", "Codec": "h264", "Conditions": [
                ["Condition": "EqualsAny", "Property": "VideoProfile",
                 "Value": "high|main|baseline|constrained baseline", "IsRequired": false],
                ["Condition": "LessThanEqual", "Property": "VideoLevel", "Value": "41", "IsRequired": false],
                ["Condition": "LessThanEqual", "Property": "Width", "Value": "1920", "IsRequired": false],
            ]]],
            "ContainerProfiles": [],
            "SubtitleProfiles": [],
        ]
    }
}

extension PlaybackRequest {
    var canOfferGoogleCast: Bool {
        (serverKind == .jellyfin || serverKind == .emby || serverKind == .plex) && localURL == nil && serverURL != nil
            && !isAudio && !isLive && !accessToken.isEmpty
            && (serverKind != .plex || deviceID?.isEmpty == false)
    }

    func belongsToGoogleCastProfile(_ session: ServerSession) -> Bool {
        canOfferGoogleCast && serverKind == session.kind && serverURL == session.baseURL
            && accountID == session.accountID && userID == session.userID && deviceID == session.deviceID
            && accessToken == session.token && authorization == session.authorization
    }
}

extension PlaybackServer {
    func resolveGoogleCast(at time: Double) async throws -> GoogleCastPlayback {
        guard request.canOfferGoogleCast, request.serverURL == baseURL,
              ["http", "https"].contains(baseURL.scheme?.lowercased() ?? ""),
              baseURL.user == nil, baseURL.password == nil else {
            throw PlaybackFailure("This video can’t be sent to Chromecast.")
        }
        let stream = try await resolve(googleCast: true)
        do {
            guard PlaybackHTTP.sameOrigin(baseURL, stream.url), stream.url.user == nil, stream.url.password == nil else {
                throw PlaybackFailure("The server returned a stream on a different address.")
            }
            let query = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let credentialName = request.serverKind == .plex ? "X-Plex-Token" : "api_key"
            let tokens = query.filter { $0.name.caseInsensitiveCompare(credentialName) == .orderedSame }
            guard tokens.count == 1, tokens.first?.value == request.accessToken else {
                throw PlaybackFailure("The receiver stream doesn’t match the current server authorization.")
            }
            let extensionName = stream.url.pathExtension.lowercased()
            let serverContainer = query.first { $0.name.caseInsensitiveCompare("Container") == .orderedSame }?.value
                ?? stream.information?.container
            let original = serverContainer?.lowercased().split(separator: ",").first.map(String.init)
            let contentType = switch (extensionName, original, stream.method) {
            case ("m3u8", _, _): "application/x-mpegURL"
            case (_, _, "Transcode"): ""
            case ("webm", _, _), (_, "webm", _): "video/webm"
            case ("mp4", _, _), ("m4v", _, _), (_, "mp4", _), (_, "m4v", _): "video/mp4"
            default: ""
            }
            guard !contentType.isEmpty else { throw PlaybackFailure("The server didn’t supply a Chromecast-compatible stream.") }
            let position = time.isFinite ? max(0, time) : 0
            let media = GoogleCastMedia(url: stream.url, contentType: contentType, title: request.title,
                                        position: min(position, stream.runtime ?? position))
            return GoogleCastPlayback(media: media, stream: stream)
        } catch {
            await release(stream)
            throw error
        }
    }
}
