import AVFoundation
import Foundation

struct PlexStreamClient {
    typealias Transport = (URLRequest) async throws -> Data
    typealias DurationProbe = (URL) async throws -> Double

    private static let videoProfile =
        "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264&audioCodec=aac)"
    private static let audioProfile =
        "add-transcode-target(type=musicProfile&context=streaming&protocol=hls&container=mpegts&audioCodec=aac)"

    let baseURL: URL
    let deviceID: String
    let token: String
    var transport: Transport = MediaServer.sendRequest
    var durationProbe: DurationProbe = { url in
        let asset = AVURLAsset(url: url)
        return try await withTaskCancellationHandler {
            try await asset.load(.duration).seconds
        } onCancel: {
            asset.cancelLoading()
        }
    }

    func resolve(_ playback: PlaybackRequest, forceTranscoding: Bool, initialTime: Double? = nil) async throws -> PlaybackServer.Stream {
        let data = try await send(PlexCatalog.route(for: .detail(playback.itemID)))
        let media = try await playbackMetadata(data, sourceID: playback.mediaSourceID)
        let requestedPosition = initialTime ?? Double(playback.resumeTicks) / 10_000_000
        let transcode = forceTranscoding || playback.maxStreamingBitrate != nil
        return try await resolvePart(media.partIndex(at: requestedPosition), of: media, playback: playback,
                                     logicalSessionID: UUID().uuidString, transcode: transcode)
    }

    private func playbackMetadata(_ data: Data, sourceID: String?) async throws -> PlexCatalog.Playable {
        do {
            return try PlexCatalog.decodePlayback(data, preferredID: sourceID)
        } catch PlexCatalog.PlaybackMetadataError.missingPartDurations(let keys) {
            let parts = try keys.map { key in
                let url = try PlexCatalog.url(base: baseURL, path: key, query: identity, token: token)
                return (key, url)
            }
            var durations: [String: Int64] = [:]
            for (key, url) in parts where durations[key] == nil {
                try Task.checkCancellation()
                let seconds = try? await durationProbe(url)
                try Task.checkCancellation()
                guard let seconds, let milliseconds = Int64(exactly: (seconds * 1_000).rounded()), milliseconds > 0 else {
                    throw PlaybackFailure("Plex could not determine the duration of a file in this title.")
                }
                durations[key] = milliseconds
            }
            return try PlexCatalog.decodePlayback(data, preferredID: sourceID, partDurations: durations)
        }
    }

    func resolvePart(_ index: Int, of media: PlexCatalog.Playable, playback: PlaybackRequest,
                     logicalSessionID: String, transcode: Bool) async throws -> PlaybackServer.Stream {
        guard media.parts.indices.contains(index) else {
            throw PlaybackFailure("Plex did not provide the selected media part.")
        }
        let part = media.parts[index]
        let multipart = media.parts.count > 1
        let activeSubtitle = playback.isAudio ? nil : part.subtitles.first(where: \.selected)
        var seenSubtitleIDs: Set<Int> = []
        let externalSubtitles = playback.isAudio ? [] : part.subtitles.compactMap(\.track).filter { track in
            guard let source = track.plexSource, (try? source.url(base: baseURL)) != nil else { return false }
            return seenSubtitleIDs.insert(track.id).inserted
        }
        let preferredSubtitle = externalSubtitles.first(where: { $0 == activeSubtitle?.track })?.id
        // Each transcoder can stop independently while Plex keeps one movie timeline.
        let encoderID = transcode && multipart ? UUID().uuidString : nil
        let url: URL
        if transcode {
            let prefix = Self.transcoder(isAudio: playback.isAudio)
            let query = transcodeQuery(itemID: playback.itemID, mediaIndex: media.mediaIndex, partIndex: index,
                                       isAudio: playback.isAudio, sessionID: encoderID ?? logicalSessionID,
                                       bitrate: playback.maxStreamingBitrate, burnSubtitle: activeSubtitle?.canBurn == true)
            _ = try await send(PlexCatalog.Route(path: prefix + "/decision", query: query))
            url = try PlexCatalog.url(base: baseURL, path: prefix + "/start.m3u8", query: query, token: token)
        } else {
            url = try PlexCatalog.url(base: baseURL, path: part.key, query: identity, token: token)
        }
        let runtime = media.runtime ?? playback.runtimeTicks.map { Double($0) / 10_000_000 }
        return PlaybackServer.Stream(url: url, sourceID: media.sourceID, sessionID: logicalSessionID, liveStreamID: nil,
                                     runtime: runtime, method: transcode ? "Transcode" : "DirectPlay",
                                     externalSubtitles: externalSubtitles, preferredExternalSubtitle: preferredSubtitle,
                                     plexMedia: multipart ? media : nil, partIndex: index, encoderSessionID: encoderID)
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
        guard stream.method == "Transcode", let id = stream.encoderSessionID ?? stream.sessionID else { return }
        _ = try? await send(PlexCatalog.Route(path: Self.transcoder(isAudio: isAudio) + "/stop", query: [
            URLQueryItem(name: "session", value: id),
            URLQueryItem(name: "X-Plex-Session-Identifier", value: id)
        ]))
    }

    func transcodeQuery(itemID: String, mediaIndex: Int, partIndex: Int = 0, isAudio: Bool,
                        sessionID: String, bitrate: Int?, burnSubtitle: Bool = false) -> [URLQueryItem] {
        var values = [
            ("path", "/library/metadata/\(itemID)"), ("mediaIndex", String(mediaIndex)), ("partIndex", String(partIndex)),
            ("protocol", "hls"), ("fastSeek", "1"), ("directPlay", "0"), ("directStream", "1"),
            ("directStreamAudio", "1"), ("subtitles", burnSubtitle && !isAudio ? "burn" : "none"), ("session", sessionID),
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
        return try await transport(request)
    }
}
