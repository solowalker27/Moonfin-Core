import Foundation

struct PlexStreamClient {
    private static let videoProfile =
        "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264&audioCodec=aac)"
    private static let audioProfile =
        "add-transcode-target(type=musicProfile&context=streaming&protocol=hls&container=mpegts&audioCodec=aac)"

    let baseURL: URL
    let deviceID: String
    let token: String

    func resolve(_ playback: PlaybackRequest, forceTranscoding: Bool) async throws -> PlaybackServer.Stream {
        let data = try await send(PlexCatalog.route(for: .detail(playback.itemID)))
        let media = try PlexCatalog.decodePlayback(data, preferredID: playback.mediaSourceID)
        let sessionID = UUID().uuidString
        let transcode = forceTranscoding || playback.maxStreamingBitrate != nil
        let url: URL
        if transcode {
            let prefix = Self.transcoder(isAudio: playback.isAudio)
            let query = transcodeQuery(itemID: playback.itemID, mediaIndex: media.mediaIndex, isAudio: playback.isAudio,
                                      sessionID: sessionID, bitrate: playback.maxStreamingBitrate)
            _ = try await send(PlexCatalog.Route(path: prefix + "/decision", query: query))
            url = try PlexCatalog.url(base: baseURL, path: prefix + "/start.m3u8", query: query, token: token)
        } else {
            url = try PlexCatalog.url(base: baseURL, path: media.partKey, query: identity, token: token)
        }
        let runtime = media.runtime ?? playback.runtimeTicks.map { Double($0) / 10_000_000 }
        return PlaybackServer.Stream(url: url, sourceID: media.sourceID, sessionID: sessionID,
                                     liveStreamID: nil, runtime: runtime, method: transcode ? "Transcode" : "DirectPlay")
    }

    func report(_ event: PlaybackServer.PlaybackEvent, playback: PlaybackRequest, stream: PlaybackServer.Stream,
                seconds: Double, paused: Bool) async {
        let state = event == .stop ? "stopped" : (paused && event == .progress ? "paused" : "playing")
        let query = PlexCatalog.timeline(itemID: playback.itemID, state: state, seconds: seconds,
                                         runtime: stream.runtime, sessionID: stream.sessionID)
        _ = try? await send(PlexCatalog.Route(path: "/:/timeline", query: query))
        if event == .stop { await release(stream, isAudio: playback.isAudio) }
    }

    func release(_ stream: PlaybackServer.Stream, isAudio: Bool) async {
        guard stream.method == "Transcode", let id = stream.sessionID else { return }
        _ = try? await send(PlexCatalog.Route(path: Self.transcoder(isAudio: isAudio) + "/stop", query: [
            URLQueryItem(name: "session", value: id),
            URLQueryItem(name: "X-Plex-Session-Identifier", value: id)
        ]))
    }

    func transcodeQuery(itemID: String, mediaIndex: Int, isAudio: Bool, sessionID: String, bitrate: Int?) -> [URLQueryItem] {
        var values = [
            ("path", "/library/metadata/\(itemID)"), ("mediaIndex", String(mediaIndex)), ("partIndex", "0"),
            ("protocol", "hls"), ("fastSeek", "1"), ("directPlay", "0"), ("directStream", "1"),
            ("directStreamAudio", "1"), ("subtitles", "none"), ("session", sessionID),
            ("X-Plex-Session-Identifier", sessionID), ("X-Plex-Platform", "Generic"),
            ("X-Plex-Client-Profile-Extra", isAudio ? Self.audioProfile : Self.videoProfile)
        ]
        if let bitrate, bitrate > 0 { values.append(("maxVideoBitrate", String(max(1, bitrate / 1_000)))) }
        return values.map { URLQueryItem(name: $0.0, value: $0.1) } + identity
    }

    private var identity: [URLQueryItem] {
        [URLQueryItem(name: "X-Plex-Product", value: "Moonfin"),
         URLQueryItem(name: "X-Plex-Client-Identifier", value: deviceID)]
    }

    private static func transcoder(isAudio: Bool) -> String {
        isAudio ? "/music/:/transcode/universal" : "/video/:/transcode/universal"
    }

    private func send(_ route: PlexCatalog.Route) async throws -> Data {
        let url = try PlexCatalog.url(base: baseURL, path: route.path, query: route.query)
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = route.method
        PlexLinkClient.configure(&request, deviceID: deviceID, token: token)
        return try await MediaServer.sendRequest(request)
    }
}
