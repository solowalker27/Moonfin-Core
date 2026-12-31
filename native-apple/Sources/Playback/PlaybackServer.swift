import Foundation

struct JellyfinHLSAudioMenu: Equatable {
    let selected: Int
    let tracks: [PlaybackInformation.Track]

    func title(for track: PlaybackInformation.Track) -> String {
        track.title ?? track.displayTitle ?? String(localized: "Audio")
    }
}

struct PlaybackServer {
    struct Stream {
        let url: URL
        let sourceID: String?
        let sessionID: String?
        let liveStreamID: String?
        let runtime: Double?
        let method: String
        var externalSubtitles: [PlaybackSubtitleTrack] = []
        #if os(iOS) || os(tvOS)
        var verifiedJellyfinHLSSecondarySubRip: [PlaybackSubtitleTrack] = []
        #endif
        var preferredExternalSubtitle: Int? = nil
        var usesPlexPreplaySubtitle = false
        var preferredPlexAudio: PlexPreplayAudio.Choice?
        var preferredPlexEmbeddedSubtitle: PlexPreplayCaptions.Choice?
        var information: PlaybackInformation? = nil
        var plexMedia: PlexCatalog.Playable?
        var partIndex = 0
        var encoderSessionID: String?
        var verifiedPlexNextUpBitrate: Int?
        var verifiedCappedSplitEpisode: PlexSplitEpisode?
        var verifiedDirectSplitEpisode: PlexSplitEpisode?
        var allowsCappedPlexSubtitleOff = false
        var nextUpPlexExternalSubtitle: PlaybackSubtitleTrack?
        var verifiedCappedPlexEmbeddedSubtitle: PlaybackEpisodeTrackIdentity?
        var usesServerEncoder = false
        var allowsLegacyVideoFallback = false
        var jellyfinBitmapTracks: [ServerRenderedSubtitleTrack] = []
        var jellyfinBitmapSelection: PlaybackSubtitleChoice?

        #if os(iOS) || os(tvOS)
        func matchesJellyfinHLSPrimarySubRip(_ track: PlaybackSubtitleTrack) -> Bool {
            guard externalSubtitles.filter({ $0.id == track.id }) == [track] else { return false }
            var verified = track
            verified.supportsSecondary = true
            return verifiedJellyfinHLSSecondarySubRip.filter { $0.id == track.id } == [verified]
        }
        #endif

        func jellyfinEmbeddedPGSTrack(_ id: Int) -> PlaybackInformation.Track? {
            guard !hasEncodedJellyfinSubtitle, jellyfinBitmapTracks.contains(where: { $0.id == id }) else { return nil }
            return information?.subtitles.first { $0.id == id && $0.codec == "PGS" && $0.isExternal == false }
        }

        var hasEncodedJellyfinSubtitle: Bool {
            guard method == "Transcode", let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            else { return false }
            let selection = PlaybackServer.jellyfinSubtitleQuery(in: items)
            return selection.methods.contains("encode") && selection.indices.contains { $0 != "-1" }
        }

        var hasMultipleParts: Bool { (plexMedia?.parts.count ?? 0) > 1 }

        var plexPart: PlexCatalog.Playable.Part? {
            guard let parts = plexMedia?.parts, parts.indices.contains(partIndex) else { return nil }
            return parts[partIndex]
        }

        var partOffset: Double { plexPart?.offset ?? 0 }

        var verifiedFinalSplitChild: PlexSplitNextUpChild? {
            guard let child = verifiedSplitChild, partIndex == child.rendition.files.count - 1 else { return nil }
            return child
        }

        var verifiedSplitChild: PlexSplitNextUpChild? {
            guard let sessionID, let logicalSession = UUID(uuidString: sessionID) else { return nil }
            let child: PlexSplitNextUpChild
            if method == "DirectPlay", let split = verifiedDirectSplitEpisode, encoderSessionID == nil {
                child = PlexSplitNextUpChild(rendition: split, session: .direct(logicalSession))
            } else if method == "Transcode", let split = verifiedCappedSplitEpisode,
                      let encoderSessionID, let encoder = UUID(uuidString: encoderSessionID), encoder != logicalSession {
                child = PlexSplitNextUpChild(rendition: split, session: .capped(encoder))
            } else {
                return nil
            }
            let split = child.rendition
            guard let media = plexMedia, sourceID == split.sourceID, media.sourceID == split.sourceID,
                  split.files.indices.contains(partIndex), media.parts.count == split.files.count,
                  zip(media.parts, split.files).allSatisfy({ $0.id == $1.partID && $0.key == $1.key }) else { return nil }
            return child
        }

        var cappedPlexAudioChoices: [PlexPreplayAudio.Choice] {
            guard method == "Transcode", verifiedPlexNextUpBitrate != nil, partIndex == 0,
                  let media = plexMedia, PlexDirectEpisodeFile(media: media) != nil,
                  let part = plexPart, let tracks = part.preplayAudio, tracks.choices.count > 1,
                  tracks.choices.contains(where: { $0.id == part.selectedAudioID }) else { return [] }
            return tracks.choices
        }

        var burnedSubtitleTracks: [ServerRenderedSubtitleTrack] {
            if !jellyfinBitmapTracks.isEmpty { return jellyfinBitmapTracks }
            guard method == "Transcode", let plexPart, plexPart.id.map({ $0 > 0 }) == true else { return [] }
            var seen: Set<Int> = []
            return plexPart.subtitles.compactMap(\.burnedTrack).filter { seen.insert($0.id).inserted }
        }

        var selectedBurnedSubtitleID: Int? {
            if case .track(let id) = jellyfinBitmapSelection { return id }
            guard method == "Transcode", !usesPlexPreplaySubtitle else { return nil }
            return plexPart?.subtitles.first(where: \.selected)?.burnedTrack?.id
        }
    }

    struct Segment: Codable, Hashable {
        let type: String
        let startTicks: Int64
        let endTicks: Int64
        var itemID: String?

        enum CodingKeys: String, CodingKey {
            case type = "Type"
            case startTicks = "StartTicks"
            case endTicks = "EndTicks"
            case itemID = "ItemId"
        }

        var kind: PlaybackMarkerKind? { PlaybackMarkerKind(serverType: type) }
        var title: String { kind?.skipTitle ?? String(localized: "Skip") }
        var range: Range<Double> { Double(startTicks) / 10_000_000..<Double(endTicks) / 10_000_000 }

        var skipTarget: Double {
            let milliseconds = endTicks / 10_000 + (endTicks % 10_000 == 0 ? 0 : 1)
            return Double(milliseconds) / 1_000
        }
    }

    enum PlaybackEvent: String {
        case start = "Sessions/Playing"
        case progress = "Sessions/Playing/Progress"
        case stop = "Sessions/Playing/Stopped"
    }

    let request: PlaybackRequest
    let baseURL: URL
    var transport: JellyfinEdlService.Transport = PlaybackHTTP.data(for:)
    var plexTransport: PlexStreamClient.Transport = MediaServer.sendRequest
    #if os(tvOS)
    let allowsExternalJellyfinPGS = true
    #else
    var allowsExternalJellyfinPGS = false
    #endif

    private var plex: PlexStreamClient? {
        guard request.serverKind == .plex, let deviceID = request.deviceID else { return nil }
        return PlexStreamClient(baseURL: baseURL, deviceID: deviceID, token: request.accessToken, transport: plexTransport)
    }

    func resolve(forceTranscoding: Bool = false, initialTime: Double? = nil,
                 allowsMatroska: Bool = false, sourceID: String? = nil, quality: StreamingQuality? = nil,
                 timeout: TimeInterval = 180, googleCast: Bool = false,
                 jellyfinBitmapSelection: PlaybackSubtitleChoice? = nil,
                 preferringNativeJellyfinSubtitle: Bool = false,
                 keepingOriginalLiveStream original: Stream? = nil,
                 recoveringLiveStream recovery: Stream? = nil) async throws -> Stream {
        if let recording = request.activeRecording {
            guard !googleCast, sourceID == nil, quality == nil, jellyfinBitmapSelection == nil else {
                throw PlaybackFailure("The active recording cannot change streams.")
            }
            return try await resolveActiveRecording(recording, timeout: timeout)
        }
        if let plex {
            if googleCast { return try await plex.resolveForChromecast(request) }
            return try await plex.resolve(request, forceTranscoding: forceTranscoding, initialTime: initialTime)
        }
        let preferredTracks = request.trackSelection.flatMap { selection in
            (request.serverKind == .jellyfin || request.serverKind == .emby) && !request.isLive && selection.isExplicit ? selection : nil
        }
        let requestedSource = recovery?.sourceID ?? sourceID ?? request.mediaSourceID ?? preferredTracks?.sourceID
        var selectedTracks: PlaybackTrackSelection? = preferredTracks.flatMap { selection in
            guard let requestedSource, let selectedSource = selection.sourceID,
                  selectedSource.caseInsensitiveCompare(requestedSource) == .orderedSame else { return nil }
            return selection
        }
        if preferringNativeJellyfinSubtitle, selectedTracks?.prefersNativeJellyfinSeriesSubtitle == true,
           selectedTracks?.audioIndex == nil, request.serverKind == .jellyfin, !googleCast, !request.isLive, !request.isAudio {
            selectedTracks = nil
        }
        if preferringNativeJellyfinSubtitle, allowsExternalJellyfinPGS, selectedTracks?.prefersNativeJellyfinExternalPGS == true,
           request.serverKind == .jellyfin, !googleCast, !request.isAudio, !request.isLive {
            selectedTracks = nil
        }
        #if os(iOS) || os(tvOS)
        if preferringNativeJellyfinSubtitle, let selection = selectedTracks, selection.prefersNativeJellyfinMovieSubtitleOff,
           selection.subtitles == .off, selection.audioIndex == nil, request.serverKind == .jellyfin,
           request.isMovie, !request.isEpisode, !request.isLive, !request.isAudio, !googleCast, !forceTranscoding,
           requestedSource?.caseInsensitiveCompare(request.itemID) == .orderedSame {
            selectedTracks = nil
        }
        #endif
        #if os(iOS) || os(tvOS)
        let eligibleJellyfinMovie = request.serverKind == .jellyfin && request.isMovie && !request.isEpisode
            && !request.isAudio && !request.isLive && request.localURL == nil && !googleCast
            && jellyfinBitmapSelection == nil && requestedSource == request.mediaSourceID
        let canonicalJellyfinMovie = eligibleJellyfinMovie
            && requestedSource?.caseInsensitiveCompare(request.itemID) == .orderedSame
        let alternateJellyfinMovie = eligibleJellyfinMovie && requestedSource?.isEmpty == false
            && selectedTracks?.hasNativeAlternateJellyfinMovieTracks(parentID: request.itemID, sourceID: requestedSource) == true
        let nativeMovie = canonicalJellyfinMovie || alternateJellyfinMovie
        let movieSubRip = nativeMovie ? selectedTracks?.nativeJellyfinMovieSubRip : nil
        let movieWebVTT = canonicalJellyfinMovie ? selectedTracks?.nativeJellyfinMovieWebVTT : nil
        let episodeExternalText = !googleCast && jellyfinBitmapSelection == nil && quality == nil
            && requestedSource == request.mediaSourceID ? request.nativeJellyfinEpisodeExternalText : nil
        let nativeSidecar = movieSubRip ?? movieWebVTT ?? episodeExternalText?.subtitle
        let movieEmbedded = nativeMovie ? selectedTracks?.nativeJellyfinMovieEmbeddedText : nil
        let movieAudio = nativeMovie ? selectedTracks?.nativeJellyfinMovieAudio : nil
        let nativeAudio = movieAudio ?? episodeExternalText?.audio
        if alternateJellyfinMovie || movieWebVTT != nil,
           let source = requestedSource, preferringNativeJellyfinSubtitle, !forceTranscoding {
            try await approveJellyfinMovieTracks(movieAudio, sourceID: source, sidecar: nativeSidecar, embedded: movieEmbedded)
        }
        if let episodeExternalText, let source = requestedSource, preferringNativeJellyfinSubtitle, !forceTranscoding {
            try await approveJellyfinEpisodeExternalText(episodeExternalText.subtitle, audio: episodeExternalText.audio, sourceID: source)
        }
        let nativeCaptionIndex = nativeSidecar?.id ?? movieEmbedded?.index
        let verifiesNativeTracks = alternateJellyfinMovie || nativeCaptionIndex != nil || nativeAudio != nil
        if verifiesNativeTracks, preferringNativeJellyfinSubtitle, !forceTranscoding {
            selectedTracks = nil
        }
        #endif
        if let jellyfinBitmapSelection, request.serverKind == .jellyfin, !googleCast, let requestedSource {
            var selection = selectedTracks ?? PlaybackTrackSelection()
            selection.changeSource(to: requestedSource)
            selection.subtitles = jellyfinBitmapSelection
            selectedTracks = selection
        }
        // A static file does not let AVFoundation resolve a provider stream index.
        let explicitCastTrack = selectedTracks.map { ($0.audioIndex ?? -1) >= 0 || $0.subtitles.needsEncoding } ?? false
        let requiresTranscoding = forceTranscoding || (googleCast ? explicitCastTrack : selectedTracks != nil)
        let isJellyfinVideo = request.serverKind == .jellyfin && !request.isAudio && !request.isLive
        #if os(iOS) || os(tvOS)
        let verifiedEpisodeStep = !forceTranscoding && quality == nil ? selectedTracks?.jellyfinEpisodeStepHLS : nil
        let stripsUnusedSubtitleEncode = jellyfinBitmapSelection == .off || verifiedEpisodeStep != nil
        #else
        let stripsUnusedSubtitleEncode = jellyfinBitmapSelection == .off
        #endif
        let offersOptimizedHLS = !googleCast && isJellyfinVideo && !forceTranscoding && selectedTracks?.subtitles.needsEncoding != true
        let bitrate: Int? = if googleCast {
            ChromecastDeviceProfile.bitrate(request.maxStreamingBitrate)
        } else if request.isLive, quality == .automatic {
            request.maxStreamingBitrate
        } else if let quality {
            quality.bitrate
        } else {
            request.maxStreamingBitrate
        }
        let encodesJellyfinBitmap = isJellyfinVideo && jellyfinBitmapSelection?.needsEncoding == true
        var profile = googleCast ? ChromecastDeviceProfile.make(maximum: request.maxStreamingBitrate)
            : Self.negotiationProfile(allowsMatroska: allowsMatroska, offersOptimizedHLS: offersOptimizedHLS,
                                      encodesJellyfinBitmap: encodesJellyfinBitmap)
        if quality != nil, let bitrate { profile["MaxStreamingBitrate"] = bitrate }
        if selectedTracks?.subtitles.needsEncoding == true,
           let subtitles = profile["SubtitleProfiles"] as? [[String: String]] {
            profile["SubtitleProfiles"] = subtitles.map { entry in
                var encoded = entry
                encoded["Method"] = "Encode"
                return encoded
            }
        }
        var payload: [String: Any] = [
            "UserId": request.userID,
            "EnableDirectPlay": !requiresTranscoding && !request.isLive,
            "EnableDirectStream": !requiresTranscoding,
            "EnableTranscoding": true,
            "AutoOpenLiveStream": request.isLive,
            "DeviceProfile": profile
        ]
        payload["MediaSourceId"] = requestedSource
        payload["MaxStreamingBitrate"] = bitrate
        if isJellyfinVideo, forceTranscoding, quality == nil {
            payload["AllowVideoStreamCopy"] = false
            payload["AllowAudioStreamCopy"] = false
        }
        if let selectedTracks {
            if let audioIndex = selectedTracks.audioIndex, audioIndex >= 0 { payload["AudioStreamIndex"] = audioIndex }
            payload["SubtitleStreamIndex"] = selectedTracks.subtitles.serverIndex
            if selectedTracks.subtitles.needsEncoding, request.serverKind == .jellyfin {
                payload["AlwaysBurnInSubtitleWhenTranscoding"] = true
            }
        }
        var playbackQuery = [URLQueryItem(name: "userId", value: request.userID)]
        if quality != nil {
            let ticks = Int64(exactly: ((initialTime ?? 0) * 10_000_000).rounded()) ?? 0
            payload["StartTimeTicks"] = max(0, ticks)
            playbackQuery.append(URLQueryItem(name: "startTimeTicks", value: String(max(0, ticks))))
            if let requestedSource { playbackQuery.append(URLQueryItem(name: "mediaSourceId", value: requestedSource)) }
            if let bitrate {
                if quality != .automatic { payload["AllowVideoStreamCopy"] = false }
                playbackQuery.append(URLQueryItem(name: "maxStreamingBitrate", value: String(bitrate)))
            }
        }

        let path = baseURL.appending(component: "Items").appending(component: request.itemID).appending(component: "PlaybackInfo")
        let url = path.appending(queryItems: playbackQuery)
        let data = try await send(url, method: "POST", body: payload, timeout: timeout, refusesRedirects: recovery != nil)

        let info = try JSONDecoder().decode(PlaybackInfo.self, from: data)
        let scopedLiveQuality = recovery == nil ? quality : quality ?? .automatic
        let protectedLiveOriginal = original ?? recovery
        if let recovery,
           info.errorCode != nil || info.sources.count != 1 || info.sessionID?.isEmpty != false
            || info.sessionID == recovery.sessionID
            || info.sources.first?.id.caseInsensitiveCompare(recovery.sourceID ?? "") != .orderedSame {
            if info.sources.count == 1, let source = info.sources.first, info.sessionID?.isEmpty == false {
                await releaseRejectedLiveQualitySource(source, sessionID: info.sessionID, quality: scopedLiveQuality,
                                                       preserving: recovery)
            }
            throw PlaybackFailure("The server did not provide a compatible stream.")
        }
        guard info.errorCode == nil else {
            if original != nil, info.sources.count == 1, let source = info.sources.first, info.sessionID?.isEmpty == false {
                await releaseRejectedLiveQualitySource(source, sessionID: info.sessionID, quality: quality, preserving: original)
            }
            if selectedTracks != nil { throw Self.selectedTrackFailure }
            throw PlaybackFailure("The server could not prepare a compatible stream.")
        }
        let candidate: Source?
        if let requestedSource {
            candidate = info.sources.first { $0.id.caseInsensitiveCompare(requestedSource) == .orderedSame }
        } else {
            candidate = info.sources.first
        }
        guard let source = candidate else {
            #if os(iOS) || os(tvOS)
            if verifiesNativeTracks {
                throw nativeCaptionIndex != nil || nativeAudio == nil ? JellyfinMovieTrackFailure.subtitleUnavailable : .audioUnavailable
            }
            #endif
            throw PlaybackFailure("The server did not provide the selected media source.")
        }

        let urlAndMethod: (URL, String)
        var usesServerEncoder = false
        let basename = request.isAudio ? "Audio" : "Videos"
        let directPath = baseURL.appending(component: basename).appending(component: request.itemID).appending(component: "stream")

        do {
            if source.supportsDirectPlay == true, !request.isLive, !requiresTranscoding {
                urlAndMethod = (directPath.appending(queryItems: [URLQueryItem(name: "Static", value: "true")]), "DirectPlay")
            } else if !requiresTranscoding, source.supportsDirectStream != false, let direct = source.directStreamURL,
                      let url = try? resolveServerURL(direct), PlaybackHTTP.sameOrigin(baseURL, url) {
                urlAndMethod = (url, "DirectStream")
            } else if let transcoding = source.transcodingURL {
                let url = try resolveServerURL(transcoding)
                let isRemux = !requiresTranscoding && !request.isLive && Self.isExplicitRemux(url)
                usesServerEncoder = true
                urlAndMethod = (url, isRemux ? "DirectStream" : "Transcode")
            } else {
                if selectedTracks != nil { throw Self.selectedTrackFailure }
                throw PlaybackFailure("The server did not provide a stream compatible with the native player.")
            }
        } catch {
            await releaseRejectedLiveQualitySource(source, sessionID: info.sessionID, quality: scopedLiveQuality,
                                                       preserving: protectedLiveOriginal)
            throw error
        }

        #if os(iOS) || os(tvOS)
        if verifiesNativeTracks {
            let captionMatches: Bool
            if let index = nativeCaptionIndex {
                let tracks = source.information.tracks.filter { $0.id == index }
                if tracks.count != 1 {
                    captionMatches = false
                } else if let nativeSidecar {
                    let matchesEpisodeFormat = episodeExternalText == nil || (tracks[0].kind == .subtitle
                        && tracks[0].isExternal == true
                        && TextSubtitleFormat(codec: tracks[0].codec) == nativeSidecar.jellyfinEpisodeStartupTextFormat)
                    captionMatches = matchesEpisodeFormat
                        && source.mediaStreams?.tracks.filter { $0.id == index } == [nativeSidecar]
                        && (movieWebVTT == nil && episodeExternalText == nil
                            || ["MP4", "MOV"].contains(source.information.container?.uppercased() ?? ""))
                } else {
                    captionMatches = tracks.first.flatMap(JellyfinMovieEmbeddedText.init) == movieEmbedded
                }
            } else {
                captionMatches = true
            }
            let audioMatches: Bool
            if let nativeAudio {
                let tracks = source.information.tracks.filter { $0.id == nativeAudio.index }
                audioMatches = tracks.count == 1 && tracks.first.flatMap(JellyfinMovieNativeAudio.init) == nativeAudio
            } else {
                audioMatches = true
            }
            if info.sources.filter({ $0.id.caseInsensitiveCompare(source.id) == .orderedSame }).count != 1
                || (episodeExternalText != nil && (info.sources.count != 1 || info.sessionID?.isEmpty != false))
                || !captionMatches || !audioMatches {
                let rejected = Stream(url: urlAndMethod.0, sourceID: source.id, sessionID: info.sessionID,
                                      liveStreamID: source.liveStreamID, runtime: nil, method: urlAndMethod.1,
                                      usesServerEncoder: usesServerEncoder)
                let released = await Task { await release(rejected, requiresAcceptedEncoderRelease: true) }.value
                try Task.checkCancellation()
                let failure: JellyfinMovieTrackFailure = audioMatches && (nativeCaptionIndex != nil || nativeAudio == nil)
                    ? .subtitleUnavailable : .audioUnavailable
                throw released ? failure : JellyfinMovieTrackFailure.unusedEncoder
            }
        }
        #endif

        guard var streamURL = URLComponents(url: urlAndMethod.0, resolvingAgainstBaseURL: false),
              PlaybackHTTP.sameOrigin(baseURL, urlAndMethod.0) else {
            await releaseRejectedLiveQualitySource(source, sessionID: info.sessionID, quality: scopedLiveQuality,
                                                       preserving: protectedLiveOriginal)
            throw PlaybackFailure("The server returned a stream on a different address.")
        }

        var query = streamURL.queryItems ?? []
        // Keep the player timeline aligned with the media. AVPlayer resumes by seeking.
        query.removeAll { $0.name.caseInsensitiveCompare("StartTimeTicks") == .orderedSame }
        if original != nil, forceTranscoding, urlAndMethod.0.pathExtension.lowercased() == "m3u8" {
            // Stock Jellyfin can omit the no-copy constraint from the returned HLS URL.
            query.removeAll { $0.name.caseInsensitiveCompare("AllowVideoStreamCopy") == .orderedSame }
            query.append(URLQueryItem(name: "AllowVideoStreamCopy", value: "false"))
        }
        if let selectedTracks, !googleCast || requiresTranscoding {
            do {
                try Self.apply(selectedTracks, source: source.id, to: &query)
            } catch {
                #if os(iOS) || os(tvOS)
                if verifiedEpisodeStep != nil, usesServerEncoder {
                    let rejected = Stream(url: urlAndMethod.0, sourceID: source.id, sessionID: info.sessionID,
                                          liveStreamID: nil, runtime: nil, method: urlAndMethod.1, usesServerEncoder: true)
                    try await releaseRejectedJellyfinHLSEpisodeStep(rejected)
                }
                #endif
                throw error
            }
        }
        if stripsUnusedSubtitleEncode, Self.jellyfinSubtitleQuery(in: query).methods == ["encode"] {
            // Jellyfin 12.4 keeps its default Encode method even when no subtitle index is selected.
            query.removeAll { $0.name.caseInsensitiveCompare("SubtitleMethod") == .orderedSame }
        }
        func appendIfAbsent(_ name: String, _ value: String?) {
            guard let value, !value.isEmpty, !query.contains(where: {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
            }) else { return }
            query.append(URLQueryItem(name: name, value: value))
        }
        appendIfAbsent("MediaSourceId", source.id)
        appendIfAbsent("PlaySessionId", info.sessionID)
        appendIfAbsent("LiveStreamId", source.liveStreamID)
        appendIfAbsent("DeviceId", request.deviceID)
        appendIfAbsent("api_key", request.accessToken)
        streamURL.queryItems = query
        guard let finalURL = streamURL.url else { throw PlaybackFailure("The server provided an invalid stream address.") }

        let ticks = source.runtimeTicks ?? request.runtimeTicks ?? 0
        let bitmapTracks: [ServerRenderedSubtitleTrack] = isJellyfinVideo && !googleCast
            ? Self.jellyfinBitmapTracks(source.information.tracks) : []
        let selectedBitmap: PlaybackSubtitleChoice?
        let (subtitleIndices, subtitleMethods) = Self.jellyfinSubtitleQuery(in: query)
        if urlAndMethod.1 == "Transcode", finalURL.pathExtension.lowercased() == "m3u8",
           subtitleMethods == ["encode"], subtitleIndices.count == 1,
           let index = Int(subtitleIndices[0]), index >= 0, bitmapTracks.contains(where: { $0.id == index }) {
            selectedBitmap = .track(index)
        } else {
            selectedBitmap = selectedTracks?.subtitles == .off && !bitmapTracks.isEmpty ? .off : nil
        }
        var externalSubtitles: [PlaybackSubtitleTrack] = []
        if urlAndMethod.1 == "DirectPlay", !request.isAudio {
            externalSubtitles = source.mediaStreams?.tracks ?? []
            #if os(iOS)
            let offersExternalPGS = allowsExternalJellyfinPGS && !request.authorization.isEmpty
                && Self.nativeVideoContainers.contains(source.information.container?.lowercased() ?? "")
            #else
            let offersExternalPGS = allowsExternalJellyfinPGS
            #endif
            if offersExternalPGS, isJellyfinVideo, !googleCast, !request.userID.isEmpty, !request.accessToken.isEmpty {
                let sidecars = source.mediaStreams?.externalPGS.filter(\.isExternalPGSSidecar) ?? []
                externalSubtitles.append(contentsOf: sidecars)
            }
        }
        var resolved = Stream(
            url: finalURL,
            sourceID: source.id,
            sessionID: info.sessionID,
            liveStreamID: source.liveStreamID,
            runtime: ticks > 0 && !request.isLive ? Double(ticks) / 10_000_000 : nil,
            method: urlAndMethod.1,
            externalSubtitles: externalSubtitles,
            information: PlaybackInformation(method: urlAndMethod.1, streamURL: finalURL, source: source.information,
                                             sourceID: source.id, playSessionID: info.sessionID),
            usesServerEncoder: usesServerEncoder,
            allowsLegacyVideoFallback: offersOptimizedHLS && finalURL.pathExtension.lowercased() == "m3u8"
                && query.contains(where: { $0.name.caseInsensitiveCompare("SegmentContainer") == .orderedSame
                    && $0.value?.caseInsensitiveCompare("mp4") == .orderedSame }),
            jellyfinBitmapTracks: bitmapTracks,
            jellyfinBitmapSelection: selectedBitmap
        )
        #if os(iOS) || os(tvOS)
        if let verifiedEpisodeStep, info.sources.count != 1 || !matchesJellyfinHLSEpisodeStep(verifiedEpisodeStep, in: resolved) {
            try await releaseRejectedJellyfinHLSEpisodeStep(resolved)
            throw Self.selectedTrackFailure
        }
        #endif
        #if os(iOS) || os(tvOS)
        let supportsCanonicalSecondarySubRip = request.isMovie || (request.isEpisode && request.episodeContext != nil)
        if !googleCast, supportsCanonicalSecondarySubRip,
           source.id.caseInsensitiveCompare(request.itemID) == .orderedSame,
           info.sources.filter({ $0.id.caseInsensitiveCompare(source.id) == .orderedSame }).count == 1,
           let hlsQuery = jellyfinHLSQuery(in: resolved) {
            let captions = Self.jellyfinSubtitleQuery(in: hlsQuery)
            if captions.indices == ["-1"], captions.methods.isEmpty || captions.methods == ["encode"] {
                let sidecars = source.mediaStreams?.tracks ?? []
                resolved.verifiedJellyfinHLSSecondarySubRip = sidecars.filter { track in
                    track.supportsSecondary && track.isJellyfinExternalSubRip
                        && source.information.tracks.filter { $0.id == track.id }.count == 1
                }
            }
        }
        if !googleCast, selectedTracks?.subtitles == .off, subtitleIndices == ["-1"],
           jellyfinHLSAudio(in: resolved) != nil {
            // The server leaves captions out of this HLS rendition. Offer only authenticated external SubRip for primary rendering.
            var rendition = resolved
            rendition.externalSubtitles = (source.mediaStreams?.tracks ?? []).filter(\.isJellyfinExternalSubRip).map { sourceTrack in
                var primaryTrack = sourceTrack
                primaryTrack.supportsSecondary = false
                return primaryTrack
            }
            return rendition
        }
        #endif
        if let recovery, !isExactJellyfinLiveRecoveryStream(resolved) {
            await releaseRejectedLiveQualityStream(resolved, preserving: recovery)
            throw PlaybackFailure("The server did not provide a compatible stream.")
        }
        return resolved
    }

    private func resolveActiveRecording(_ recording: JellyfinActiveRecording, timeout: TimeInterval) async throws -> Stream {
        let invalid = PlaybackFailure("The server did not provide a stream for the active recording.")
        guard recording.authorizes(request), request.serverURL == baseURL else { throw invalid }
        let path = baseURL.appending(component: "Items").appending(component: recording.recordingID).appending(component: "PlaybackInfo")

        func playbackInfo(fileSource: String?) async throws -> PlaybackInfo {
            var fields: [String: Any] = [
                "UserId": request.userID, "EnableDirectPlay": false, "EnableDirectStream": false,
                "EnableTranscoding": true, "AutoOpenLiveStream": false, "DeviceProfile": Self.deviceProfile
            ]
            fields["MediaSourceId"] = fileSource
            fields["MaxStreamingBitrate"] = request.maxStreamingBitrate
            var query = [URLQueryItem(name: "userId", value: request.userID)]
            if let fileSource { query.append(URLQueryItem(name: "mediaSourceId", value: fileSource)) }
            let data = try await send(path.appending(queryItems: query), method: "POST", body: fields,
                                      timeout: timeout, exactResponse: true)
            return try JSONDecoder().decode(PlaybackInfo.self, from: data)
        }

        let pinned = try await playbackInfo(fileSource: recording.fileSourceID)
        let selected: PlaybackInfo
        if pinned.errorCode == "NoCompatibleStream", pinned.sources.isEmpty {
            try Task.checkCancellation()
            selected = try await playbackInfo(fileSource: nil)
        } else {
            selected = pinned
        }
        guard selected.errorCode == nil, selected.sources.count == 1, let source = selected.sources.first,
              source.isInfiniteStream == true, source.requiresOpening != true, source.liveStreamID == nil,
              source.supportsDirectPlay != true, !source.id.isEmpty,
              let sessionID = selected.sessionID, !sessionID.isEmpty,
              let route = source.transcodingURL, let url = try? resolveServerURL(route),
              let activeURL = activeRecordingURL(url, recording: recording, sourceID: source.id, sessionID: sessionID) else { throw invalid }
        if pinned.errorCode == nil, !JellyfinActiveRecording.sameID(source.id, recording.fileSourceID) { throw invalid }
        return Stream(url: activeURL, sourceID: source.id, sessionID: sessionID, liveStreamID: nil, runtime: nil,
                      method: "Transcode",
                      information: PlaybackInformation(method: "Transcode", streamURL: activeURL, source: source.information,
                                                       sourceID: source.id, playSessionID: sessionID),
                      usesServerEncoder: true)
    }

    private func activeRecordingURL(_ url: URL, recording: JellyfinActiveRecording, sourceID: String, sessionID: String) -> URL? {
        let path = url.pathComponents
        let prefix = baseURL.appending(component: "Videos").deletingLastPathComponent().pathComponents
        guard PlaybackHTTP.sameOrigin(baseURL, url), url.user == nil, url.password == nil,
              path.count == prefix.count + 3, Array(path.dropLast(3)) == prefix,
              path[path.count - 3].lowercased() == "videos",
              JellyfinActiveRecording.sameID(path[path.count - 2], recording.recordingID),
              let leaf = path.last?.lowercased(), ["master.m3u8", "main.m3u8"].contains(leaf),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false), components.fragment == nil else { return nil }

        var query = components.queryItems ?? []
        func matching(_ name: String) -> [URLQueryItem] {
            query.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        func constrain(_ name: String, to expected: String) -> Bool {
            let supplied = matching(name)
            if supplied.isEmpty { query.append(URLQueryItem(name: name, value: expected)); return true }
            return supplied.count == 1 && supplied[0].value == expected
        }
        let mediaSource = matching("MediaSourceId")
        let user = matching("UserId")
        guard matching("Params").isEmpty, matching("Static").isEmpty,
              mediaSource.count == 1, let suppliedSource = mediaSource[0].value,
              JellyfinActiveRecording.sameID(suppliedSource, sourceID),
              user.isEmpty || (user.count == 1 && user[0].value == request.userID),
              constrain("PlaySessionId", to: sessionID), constrain("api_key", to: request.accessToken),
              let deviceID = request.deviceID, !deviceID.isEmpty, constrain("DeviceId", to: deviceID) else { return nil }
        query.removeAll { $0.name.caseInsensitiveCompare("StartTimeTicks") == .orderedSame }
        components.queryItems = query
        return components.url
    }

    private static func jellyfinBitmapTracks(_ streams: [PlaybackInformation.Track]) -> [ServerRenderedSubtitleTrack] {
        let byIndex = Dictionary(grouping: streams.filter { $0.kind == .subtitle }, by: \.id)
        return streams.compactMap { stream in
            guard stream.kind == .subtitle, stream.codec == "PGS", stream.isExternal == false, byIndex[stream.id]?.count == 1 else { return nil }
            let title = stream.title ?? stream.displayTitle ?? String(localized: "Subtitle \(stream.id)")
            return ServerRenderedSubtitleTrack(id: stream.id, title: title)
        }
    }

    private static func isExplicitRemux(_ url: URL) -> Bool {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func values(_ key: String) -> [String] {
            query.filter { $0.name.caseInsensitiveCompare(key) == .orderedSame }.map { $0.value?.lowercased() ?? "" }
        }
        let copyOptions = ["AllowVideoStreamCopy", "AllowAudioStreamCopy", "EnableAutoStreamCopy"]
        guard copyOptions.allSatisfy({ values($0).allSatisfy { $0 == "true" || $0 == "1" } }) else { return false }
        // The capability flag and codec list do not establish that this URL copies both streams.
        return values("VideoCodec") == ["copy"] && values("AudioCodec") == ["copy"]
    }

    private static var selectedTrackFailure: PlaybackFailure {
        PlaybackFailure("The server could not apply the selected tracks.")
    }

    private static func apply(_ tracks: PlaybackTrackSelection, source: String, to query: inout [URLQueryItem]) throws {
        var required = [URLQueryItem(name: "MediaSourceId", value: source)]
        if let index = tracks.audioIndex, index >= 0 {
            required.append(URLQueryItem(name: "AudioStreamIndex", value: String(index)))
        }
        if let index = tracks.subtitles.serverIndex {
            required.append(URLQueryItem(name: "SubtitleStreamIndex", value: String(index)))
        }
        if tracks.subtitles.needsEncoding {
            required.append(URLQueryItem(name: "SubtitleMethod", value: "Encode"))
        }
        guard !query.contains(where: { $0.name.caseInsensitiveCompare("Static") == .orderedSame
            && ["true", "1"].contains($0.value?.lowercased() ?? "") }) else { throw selectedTrackFailure }
        for field in required {
            let existing = query.filter { $0.name.caseInsensitiveCompare(field.name) == .orderedSame }
            guard existing.allSatisfy({ $0.value?.caseInsensitiveCompare(field.value ?? "") == .orderedSame }) else {
                throw selectedTrackFailure
            }
            if existing.isEmpty { query.append(field) }
        }
    }

    #if os(iOS) || os(tvOS)
    func cleanJellyfinHLSEpisodeStepMenu(in stream: Stream) -> JellyfinHLSAudioMenu? {
        guard request.isEpisode, request.trackSelection?.subtitles == .off,
              stream.sourceID?.caseInsensitiveCompare(request.itemID) == .orderedSame,
              stream.information?.container == "MKV", stream.information?.video?.codec == "MPEG4",
              let query = jellyfinHLSQuery(in: stream) else { return nil }
        let subtitles = Self.jellyfinSubtitleQuery(in: query)
        guard subtitles.indices == ["-1"], !subtitles.methods.contains("encode") else { return nil }
        return jellyfinHLSAudio(in: stream)
    }

    func matchesJellyfinHLSEpisodeStep(_ expected: JellyfinEpisodeStepHLS, in stream: Stream) -> Bool {
        guard let menu = cleanJellyfinHLSEpisodeStepMenu(in: stream) else { return false }
        guard let audio = expected.audio else { return true }
        let offered = menu.tracks.first(where: { $0.id == menu.selected }).flatMap(JellyfinMovieNativeAudio.init)
        return menu.selected == audio.index && offered == audio && audio.hasUniqueNativeLanguage(in: menu.tracks)
    }

    private func releaseRejectedJellyfinHLSEpisodeStep(_ stream: Stream) async throws {
        let released = await Task { await release(stream, requiresAcceptedEncoderRelease: true) }.value
        try Task.checkCancellation()
        guard released else { throw PlaybackFailure("Jellyfin did not confirm the unused playback session ended.") }
    }
    #endif

    #if os(iOS) || os(tvOS)
    func jellyfinHLSAudio(in stream: Stream) -> JellyfinHLSAudioMenu? {
        #if os(iOS)
        let supportsTitle = request.isMovie || (request.iPhoneEpisodeAllowsHLSAudio && request.isEpisode && request.episodeContext != nil)
        #else
        let supportsEpisode = request.isEpisode && request.episodeContext != nil && request.trackSelection?.subtitles == .off
        let supportsTitle = request.isMovie || supportsEpisode
        #endif
        guard supportsTitle, let query = jellyfinHLSQuery(in: stream) else { return nil }
        let subtitles = Self.jellyfinSubtitleQuery(in: query)
        let selection = query.filter { $0.name.caseInsensitiveCompare("AudioStreamIndex") == .orderedSame }
        guard selection.count == 1, let selected = selection.first?.value.flatMap(Int.init),
              subtitles.indices.isEmpty || subtitles.indices == ["-1"],
              let audio = stream.information?.audio, audio.count > 1,
              Set(audio.map(\.id)).count == audio.count,
              audio.contains(where: { $0.id == selected }) else { return nil }
        return JellyfinHLSAudioMenu(selected: selected, tracks: audio)
    }

    private func jellyfinHLSQuery(in stream: Stream, isAudio: Bool = false) -> [URLQueryItem]? {
        guard request.serverKind == .jellyfin, !request.isLive, request.isAudio == isAudio,
              request.localURL == nil, request.activeRecording == nil, request.cinemaPreroll == nil,
              !request.userID.isEmpty, !request.accessToken.isEmpty, !request.authorization.isEmpty,
              request.deviceID?.isEmpty == false, stream.method == "Transcode", stream.usesServerEncoder,
              let source = stream.sourceID, !source.isEmpty, let session = stream.sessionID, !session.isEmpty,
              stream.liveStreamID == nil, PlaybackHTTP.sameOrigin(baseURL, stream.url),
              let endpoint = URLComponents(url: stream.url, resolvingAgainstBaseURL: false),
              endpoint.user == nil, endpoint.password == nil, endpoint.fragment == nil else { return nil }
        let path = stream.url.pathComponents
        let prefix = baseURL.pathComponents.isEmpty ? ["/"] : baseURL.pathComponents
        func compactID(_ id: String) -> String {
            (UUID(uuidString: id)?.uuidString.replacingOccurrences(of: "-", with: "") ?? id).lowercased()
        }
        guard path.count == prefix.count + 3, Array(path.dropLast(3)) == prefix,
              path[prefix.count].caseInsensitiveCompare(isAudio ? "Audio" : "Videos") == .orderedSame,
              compactID(path[prefix.count + 1]) == compactID(request.itemID),
              let leaf = path.last?.lowercased(), ["master.m3u8", "main.m3u8"].contains(leaf) else { return nil }
        let query = endpoint.queryItems ?? []
        func value(_ name: String) -> String? {
            let matches = query.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            return matches.count == 1 ? matches[0].value : nil
        }
        guard value("MediaSourceId")?.caseInsensitiveCompare(source) == .orderedSame,
              value("PlaySessionId") == session else { return nil }
        return query
    }

    #if os(tvOS)
    func isCanonicalTVAlbumEncoder(_ stream: Stream) -> Bool {
        guard !request.isAudiobook, let source = stream.sourceID,
              source.caseInsensitiveCompare(request.itemID) == .orderedSame,
              let information = stream.information, information.container == "OGG", information.sourceVideo == nil,
              information.sourceAudio.count == 1, information.sourceAudio.first?.codec?.caseInsensitiveCompare("Opus") == .orderedSame,
              let query = jellyfinHLSQuery(in: stream, isAudio: true) else { return false }
        func value(_ name: String) -> String? {
            let matches = query.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            return matches.count == 1 ? matches[0].value : nil
        }
        return value("AudioCodec")?.caseInsensitiveCompare("AAC") == .orderedSame
            && value("DeviceId") == request.deviceID && value("api_key") == request.accessToken
            && !query.contains { $0.name.caseInsensitiveCompare("Params") == .orderedSame }
    }
    #endif

    func replacingJellyfinHLSAudio(_ id: Int, in previous: Stream, position: Double,
                                       quality: StreamingQuality?, forceTranscoding: Bool) async throws -> Stream {
        guard let original = jellyfinHLSAudio(in: previous), id != original.selected,
              original.tracks.contains(where: { $0.id == id }), let source = previous.sourceID else {
            throw Self.selectedTrackFailure
        }
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: source)
        selection.audioIndex = id
        selection.subtitles = .off
        var selectedRequest = request
        selectedRequest.trackSelection = selection
        let resolver = PlaybackServer(request: selectedRequest, baseURL: baseURL, transport: transport)
        let replacement = try await resolver.resolve(forceTranscoding: forceTranscoding, initialTime: position,
                                                     sourceID: source, quality: quality, jellyfinBitmapSelection: .off)
        guard let session = replacement.sessionID, !session.isEmpty, session != previous.sessionID else {
            throw PlaybackFailure("The server did not provide a new playback session.")
        }
        guard replacement.sourceID?.caseInsensitiveCompare(source) == .orderedSame,
              replacement.runtime == previous.runtime, let selected = jellyfinHLSAudio(in: replacement),
              selected.selected == id,
              Self.jellyfinSubtitleQuery(in: URLComponents(url: replacement.url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .indices == ["-1"] else {
            await release(replacement)
            throw Self.selectedTrackFailure
        }
        selection.refreshAudioIndex(for: source, before: original.tracks, after: selected.tracks)
        guard selection.audioIndex == id else {
            await release(replacement)
            throw Self.selectedTrackFailure
        }
        return replacement
    }
    #endif

    #if os(iOS) || os(tvOS)
    enum JellyfinHLSQualitySubtitle: Equatable {
        case secondarySubRip(PlaybackSubtitleTrack)
        case primarySubRip(PlaybackSubtitleTrack, secondary: PlaybackSubtitleTrack?)
        case primaryEmbeddedPGS(PlaybackInformation.Track)

        func matches(_ stream: Stream) -> Bool {
            switch self {
            case .secondarySubRip(let track):
                return stream.verifiedJellyfinHLSSecondarySubRip.filter { $0.id == track.id } == [track]
            case .primarySubRip(let track, let secondary):
                guard stream.matchesJellyfinHLSPrimarySubRip(track) else { return false }
                guard let secondary else { return true }
                return secondary.id != track.id && Self.secondarySubRip(secondary).matches(stream)
            case .primaryEmbeddedPGS(let track):
                return stream.jellyfinEmbeddedPGSTrack(track.id) == track
            }
        }
    }

    func replacingJellyfinHLSQuality(_ choice: StreamingQuality, in previous: Stream,
                                     retaining subtitle: JellyfinHLSQualitySubtitle?, position: Double) async throws -> Stream {
        guard let source = previous.sourceID,
              let audio = jellyfinCleanHLSAudioTrack(in: previous) else {
            throw PlaybackFailure("The current stream cannot change streaming quality.")
        }
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: source)
        selection.audioIndex = audio.id
        selection.subtitles = .off
        var selectedRequest = request
        selectedRequest.trackSelection = selection
        let resolver = PlaybackServer(request: selectedRequest, baseURL: baseURL, transport: transport)
        let replacement = try await resolver.resolve(forceTranscoding: choice != .automatic, initialTime: position,
                                                     sourceID: source, quality: choice, jellyfinBitmapSelection: .off)
        guard let session = replacement.sessionID, !session.isEmpty, session != previous.sessionID else {
            throw PlaybackFailure("The server did not provide a new playback session.")
        }
        guard replacement.sourceID?.caseInsensitiveCompare(source) == .orderedSame,
              replacement.runtime == previous.runtime, jellyfinCleanHLSAudioTrack(in: replacement, at: choice) == audio else {
            await release(replacement)
            throw PlaybackFailure("The server did not provide a stream on the original media timeline.")
        }
        if let subtitle, !subtitle.matches(replacement) {
            await release(replacement)
            throw PlaybackFailure(String(localized: "The selected subtitle is unavailable."))
        }
        return replacement
    }

    func jellyfinCleanHLSAudioTrack(in stream: Stream, at quality: StreamingQuality? = nil) -> PlaybackInformation.Track? {
        guard let query = jellyfinHLSQuery(in: stream) else { return nil }
        let subtitles = Self.jellyfinSubtitleQuery(in: query)
        guard subtitles.indices == ["-1"], subtitles.methods.isEmpty || subtitles.methods == ["encode"],
              !query.contains(where: { $0.name.caseInsensitiveCompare("Params") == .orderedSame }) else { return nil }
        if let bitrate = quality?.bitrate {
            let video = query.filter { $0.name.caseInsensitiveCompare("VideoBitrate") == .orderedSame }
            guard video.count == 1, let value = video.first?.value.flatMap(Int.init), value > 0, value <= bitrate else { return nil }
        }
        let audio = query.filter { $0.name.caseInsensitiveCompare("AudioStreamIndex") == .orderedSame }
        guard audio.count == 1, let index = audio.first?.value.flatMap(Int.init), index >= 0,
              let tracks = stream.information?.audio.filter({ $0.id == index }), tracks.count == 1 else { return nil }
        return tracks.first
    }
    #endif

    func resolveQuality(_ choice: StreamingQuality, replacing stream: Stream, position: Double,
                        jellyfinBitmapSelection: PlaybackSubtitleChoice? = nil) async throws -> Stream {
        guard request.serverKind == .jellyfin || request.serverKind == .emby,
              let source = stream.sourceID, !source.isEmpty, let session = stream.sessionID, !session.isEmpty else {
            throw PlaybackFailure("The current stream cannot change streaming quality.")
        }
        let selectedBitmap = jellyfinBitmapSelection ?? stream.jellyfinBitmapSelection
        let replacement = try await resolve(forceTranscoding: choice != .automatic, initialTime: position,
                                            sourceID: source, quality: choice, jellyfinBitmapSelection: selectedBitmap)
        guard let replacementID = replacement.sessionID, !replacementID.isEmpty, replacementID != session else {
            throw PlaybackFailure("The server did not provide a new playback session.")
        }
        let query = URLComponents(url: replacement.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let urlSource = query.first { $0.name.caseInsensitiveCompare("MediaSourceId") == .orderedSame }?.value
        let urlSession = query.first { $0.name.caseInsensitiveCompare("PlaySessionId") == .orderedSame }?.value
        guard urlSource?.caseInsensitiveCompare(source) == .orderedSame, urlSession == replacementID,
              replacement.liveStreamID == nil, replacement.method == "DirectPlay"
                || (replacement.url.pathExtension.lowercased() == "m3u8"
                    && (replacement.method == "Transcode" || (choice == .automatic && replacement.method == "DirectStream"))),
              selectedBitmap == nil || Self.confirmsJellyfinBitmapSelection(selectedBitmap, previous: stream, replacement: replacement) else {
            await release(replacement)
            throw PlaybackFailure("The server did not provide a stream on the original media timeline.")
        }
        return replacement
    }

    func replacingJellyfinBitmapSubtitle(_ id: Int?, in previous: Stream, position: Double,
                                        quality: StreamingQuality) async throws -> Stream {
        guard request.serverKind == .jellyfin, !request.isAudio, !request.isLive, request.localURL == nil,
              !previous.jellyfinBitmapTracks.isEmpty,
              id.map({ candidate in previous.jellyfinBitmapTracks.contains { $0.id == candidate } })
                ?? (previous.selectedBurnedSubtitleID != nil) else {
            throw Self.selectedTrackFailure
        }
        return try await resolveQuality(quality, replacing: previous, position: position,
                                        jellyfinBitmapSelection: id.map(PlaybackSubtitleChoice.track) ?? .off)
    }

    private static func confirmsJellyfinBitmapSelection(_ selection: PlaybackSubtitleChoice?,
                                                       previous: Stream, replacement: Stream) -> Bool {
        guard replacement.jellyfinBitmapSelection == selection,
              replacement.jellyfinBitmapTracks == previous.jellyfinBitmapTracks,
              replacement.url.pathExtension.lowercased() == "m3u8",
              let index = selection?.serverIndex else { return false }
        let query = URLComponents(url: replacement.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let (indices, methods) = jellyfinSubtitleQuery(in: query)
        guard indices == [String(index)],
              !query.contains(where: { $0.name.caseInsensitiveCompare("Params") == .orderedSame }) else { return false }
        return index < 0 ? methods.isEmpty : replacement.method == "Transcode" && methods == ["encode"]
    }

    private static func jellyfinSubtitleQuery(in query: [URLQueryItem]) -> (indices: [String], methods: [String]) {
        func values(_ name: String) -> [String] {
            query.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map { $0.value ?? "" }
        }
        return (values("SubtitleStreamIndex"), values("SubtitleMethod").map { $0.lowercased() })
    }

    func resolveLiveQuality(_ choice: StreamingQuality, replacing stream: Stream,
                            keepingOriginalOpen: Bool = false) async throws -> Stream {
        guard request.isLive, request.serverKind == .jellyfin || request.serverKind == .emby,
              let previousSessionID = stream.sessionID, !previousSessionID.isEmpty,
              stream.liveStreamID?.isEmpty == false else {
            throw PlaybackFailure("The current tuner cannot change streaming quality.")
        }
        let original = keepingOriginalOpen ? stream : nil
        let replacement = try await resolve(forceTranscoding: choice != .automatic, initialTime: 0, quality: choice,
                                            timeout: 30, keepingOriginalLiveStream: original)
        let query = URLComponents(url: replacement.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            query.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        guard let sessionID = replacement.sessionID, !sessionID.isEmpty, sessionID != previousSessionID,
              let sourceID = replacement.sourceID, !sourceID.isEmpty,
              let tunerID = replacement.liveStreamID, !tunerID.isEmpty, value("LiveStreamId") == tunerID,
              value("PlaySessionId") == sessionID, value("MediaSourceId")?.caseInsensitiveCompare(sourceID) == .orderedSame,
              replacement.url.pathExtension.lowercased() == "m3u8",
              !keepingOriginalOpen || isJellyfinChannelHLS(replacement.url),
              replacement.method == "Transcode" || (choice == .automatic && replacement.method == "DirectStream") else {
            await releaseRejectedLiveQualityStream(replacement, preserving: original)
            throw PlaybackFailure("The server did not provide a new live HLS session at the selected bitrate.")
        }
        return replacement
    }

    func verifyJellyfinLiveQualityPlaylist(_ stream: Stream) async throws {
        let failure = PlaybackFailure("The server could not play the live channel at the selected bitrate.")
        guard isJellyfinChannelHLS(stream.url) else { throw failure }
        var playlistRequest = URLRequest(url: stream.url, timeoutInterval: 15)
        playlistRequest.setValue(request.authorization, forHTTPHeaderField: "Authorization")
        playlistRequest.setValue("application/vnd.apple.mpegurl, application/x-mpegurl", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport(playlistRequest)
        guard response.statusCode == 200, response.url == stream.url, data.count <= ProtectedHLSPlaylist.maximumSize,
              let source = String(data: data, encoding: .utf8) else { throw failure }
        let lines = source.split(whereSeparator: \.isNewline)
        guard lines.first == "#EXTM3U", lines.contains(where: { !$0.hasPrefix("#") }),
              lines.contains(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") || $0.hasPrefix("#EXTINF:") }) else { throw failure }
    }

    func isExactJellyfinLiveRecoveryStream(_ stream: Stream) -> Bool {
        guard request.serverKind == .jellyfin, request.isLive, request.localURL == nil,
              !request.accessToken.isEmpty, !request.authorization.isEmpty, !request.userID.isEmpty,
              PlaybackHTTP.sameOrigin(baseURL, stream.url), stream.url.pathExtension.lowercased() == "m3u8",
              isJellyfinChannelHLS(stream.url), stream.method == "Transcode" || stream.method == "DirectStream",
              let sessionID = stream.sessionID, !sessionID.isEmpty,
              let sourceID = stream.sourceID, !sourceID.isEmpty,
              let tunerID = stream.liveStreamID, !tunerID.isEmpty,
              let query = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        func matches(_ name: String, _ value: String) -> Bool {
            query.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value) == [value]
        }
        return matches("PlaySessionId", sessionID) && matches("MediaSourceId", sourceID) && matches("LiveStreamId", tunerID)
    }

    private func isJellyfinChannelHLS(_ url: URL) -> Bool {
        let prefix = baseURL.appending(component: "Videos").deletingLastPathComponent().pathComponents
        let parts = url.pathComponents
        return parts.count == prefix.count + 3 && Array(parts.dropLast(3)) == prefix
            && parts[parts.count - 3].lowercased() == "videos"
            && JellyfinActiveRecording.sameID(parts[parts.count - 2], request.itemID)
    }

    private func releaseRejectedLiveQualitySource(_ source: Source, sessionID: String?, quality: StreamingQuality?,
                                                  preserving original: Stream?) async {
        guard request.isLive, quality != nil, let tunerID = source.liveStreamID, !tunerID.isEmpty else { return }
        let rejected = Stream(url: baseURL, sourceID: source.id, sessionID: sessionID, liveStreamID: tunerID,
                              runtime: nil, method: source.transcodingURL == nil ? "DirectStream" : "Transcode")
        await releaseRejectedLiveQualityStream(rejected, preserving: original)
    }

    private func releaseRejectedLiveQualityStream(_ rejected: Stream, preserving original: Stream?) async {
        if let original, rejected.sessionID == original.sessionID {
            guard rejected.liveStreamID != original.liveStreamID else { return }
            let tunerOnly = Stream(url: rejected.url, sourceID: rejected.sourceID, sessionID: nil,
                                   liveStreamID: rejected.liveStreamID, runtime: nil, method: rejected.method)
            await release(tunerOnly)
        } else {
            await release(rejected)
        }
    }

    func resolvePart(_ index: Int, of stream: Stream) async throws -> Stream {
        guard let plex else { throw PlaybackFailure("The server did not provide the selected media part.") }
        return try await plex.resolvePart(index, of: stream, playback: request)
    }

    func replacingCappedPlexAudio(_ choice: PlexPreplayAudio.Choice, in stream: Stream) async throws -> Stream {
        guard let plex else { throw PlaybackFailure(String(localized: "Plex couldn’t verify the selected audio for this file.")) }
        return try await plex.replacingCappedAudio(choice, in: stream, playback: request)
    }

    func replacingBurnedSubtitle(_ id: Int?, in stream: Stream) async throws -> Stream {
        guard let plex else { throw PlaybackFailure("This server cannot render a different subtitle during playback.") }
        return try await plex.replacingBurnedSubtitle(id, in: stream, playback: request)
    }

    func discardBurnedSubtitleReplacement(_ replacement: Stream, restoring original: Stream) async {
        guard let plex else { return }
        await plex.release(replacement, isAudio: false)
        await plex.restoreSubtitleSelection(in: original)
    }

    func loadSegments(runtime: Double?, includesAdditionalJellyfinMarkers: Bool = false,
                      preservesIntroAndCredits: Bool = true) async throws -> [Segment] {
        if request.serverKind == .plex {
            guard let plex, !request.accessToken.isEmpty else { return [] }
            return try await plex.loadMarkers(itemID: request.itemID, runtime: runtime)
        }
        let url = baseURL.appending(component: "MediaSegments").appending(component: request.itemID)
        var exactAdditionalMarkers = includesAdditionalJellyfinMarkers && request.serverKind == .jellyfin
        let data: Data
        if exactAdditionalMarkers {
            do {
                data = try await send(url, refusesRedirects: true)
            } catch where preservesIntroAndCredits && !Task.isCancelled {
                exactAdditionalMarkers = false
                data = try await send(url)
            }
        } else {
            data = try await send(url)
        }
        let index = try JSONDecoder().decode(Segments.self, from: data)
        return index.items.filter { segment in
            guard let kind = segment.kind, segment.startTicks >= 0, segment.endTicks > segment.startTicks else { return false }
            if kind.isIntroOrCredits { return true }
            guard exactAdditionalMarkers, let runtime, runtime.isFinite,
                  segment.itemID?.caseInsensitiveCompare(request.itemID) == .orderedSame else { return false }
            return segment.range.upperBound <= runtime
        }
    }

    @discardableResult
    func report(_ event: PlaybackEvent, stream: Stream, seconds: Double, paused: Bool, muted: Bool,
                volume: Int? = nil, canSeek: Bool? = nil, confirmsPlexEncoderRelease: Bool = false,
                requiresAcceptedJellyfinStop: Bool = false, refusesJellyfinStopRedirects: Bool = false, releaseAfterStop: Bool = true,
                requiresAcceptedJellyfinEncoderRelease: Bool = false) async -> Bool {
        if let plex {
            return await plex.report(event, playback: request, stream: stream, seconds: seconds, paused: paused,
                                     confirmsEncoderRelease: confirmsPlexEncoderRelease)
        }
        let ticks = Int64(exactly: (seconds * 10_000_000).rounded()) ?? 0
        var payload: [String: Any] = [
            "ItemId": request.itemID,
            "PositionTicks": max(0, ticks),
            "CanSeek": canSeek ?? !request.isLive,
            "IsPaused": paused,
            "IsMuted": muted,
            "PlayMethod": stream.method,
            "RepeatMode": "RepeatNone"
        ]
        payload["VolumeLevel"] = volume
        payload["MediaSourceId"] = stream.sourceID
        payload["PlaySessionId"] = stream.sessionID
        payload["SubtitleStreamIndex"] = stream.jellyfinBitmapSelection?.serverIndex
        if event != .stop {
            payload["LiveStreamId"] = stream.liveStreamID
        }

        // Jellyfin also releases a tuner when a stop report includes its ID.
        // Leave that release to the explicit close so shared viewers stay connected.
        #if os(tvOS)
        let requiresExactResponse = event == .stop
            && (refusesJellyfinStopRedirects || (requiresAcceptedJellyfinStop && isCanonicalTVAlbumEncoder(stream)))
        #else
        let requiresExactResponse = event == .stop && refusesJellyfinStopRedirects
        #endif
        let reported = (try? await send(baseURL.appending(path: event.rawValue), method: "POST", body: payload,
                                         refusesRedirects: requiresExactResponse)) != nil
        guard event == .stop, releaseAfterStop else { return reported }
        if requiresAcceptedJellyfinStop && !reported { return false }
        let released = await release(stream, requiresAcceptedEncoderRelease: requiresAcceptedJellyfinEncoderRelease)
        return reported && released
    }

    @discardableResult
    func release(_ stream: Stream, requiresAcceptedEncoderRelease: Bool = false,
                 refusesLiveCloseRedirects: Bool = false) async -> Bool {
        if let plex {
            await plex.release(stream, isAudio: request.isAudio)
            return true
        }
        var released = true
        if let liveStreamID = stream.liveStreamID, !liveStreamID.isEmpty {
            let url = baseURL.appending(path: "LiveStreams/Close")
                .appending(queryItems: [URLQueryItem(name: "LiveStreamId", value: liveStreamID)])
            released = (try? await send(url, method: "POST", refusesRedirects: refusesLiveCloseRedirects)) != nil
        }
        if stream.usesServerEncoder || stream.method == "Transcode" {
            guard let deviceID = request.deviceID, !deviceID.isEmpty,
                  let sessionID = stream.sessionID, !sessionID.isEmpty else {
                return released && !requiresAcceptedEncoderRelease
            }
            let url = baseURL.appending(path: "Videos/ActiveEncodings").appending(queryItems: [
                URLQueryItem(name: "deviceId", value: deviceID),
                URLQueryItem(name: "playSessionId", value: sessionID)
            ])
            #if os(tvOS)
            let requiresExactResponse = requiresAcceptedEncoderRelease && isCanonicalTVAlbumEncoder(stream)
            #else
            let requiresExactResponse = false
            #endif
            let encoderReleased = (try? await send(url, method: "DELETE", refusesRedirects: requiresExactResponse)) != nil
            if requiresAcceptedEncoderRelease { released = released && encoderReleased }
        }
        return released
    }

    #if os(iOS) || os(tvOS)
    private func approveJellyfinMovieTracks(_ audio: JellyfinMovieNativeAudio?, sourceID: String,
                                              sidecar: PlaybackSubtitleTrack?, embedded: JellyfinMovieEmbeddedText?) async throws {
        let path = baseURL.appending(component: "Users").appending(component: request.userID)
            .appending(component: "Items").appending(component: request.itemID)
        let url = path.appending(queryItems: [URLQueryItem(name: "Fields", value: "MediaSources")])
        let item: MediaItem
        let unavailable: JellyfinMovieTrackFailure = audio == nil ? .subtitleUnavailable : .audioUnavailable
        do {
            let data = try await send(url, exactResponse: true)
            item = try JSONDecoder().decode(MediaItem.self, from: data)
        } catch {
            try Task.checkCancellation()
            throw unavailable
        }
        guard item.id.caseInsensitiveCompare(request.itemID) == .orderedSame, item.type == "Movie",
              let sources = item.mediaSources,
              sources.filter({ $0.id.caseInsensitiveCompare(item.id) == .orderedSame }).count == 1,
              sources.filter({ $0.id == sourceID }).count == 1,
              let source = sources.first(where: { $0.id == sourceID }),
              source.mediaInformation?.container?.uppercased() == "MP4" else {
            throw unavailable
        }
        if let audio {
            let tracks = source.mediaInformation?.tracks.filter { $0.id == audio.index } ?? []
            guard tracks.count == 1, tracks.first.flatMap(JellyfinMovieNativeAudio.init) == audio else {
                throw JellyfinMovieTrackFailure.audioUnavailable
            }
        }
        if let captionIndex = sidecar?.id ?? embedded?.index {
            let matches = source.mediaInformation?.tracks.filter { $0.id == captionIndex } ?? []
            guard matches.count == 1, let track = matches.first else { throw JellyfinMovieTrackFailure.subtitleUnavailable }
            if let sidecar {
                guard track.isExternal == true, source.subtitleStreams?.tracks.filter({ $0.id == captionIndex }) == [sidecar] else {
                    throw JellyfinMovieTrackFailure.subtitleUnavailable
                }
            } else if JellyfinMovieEmbeddedText(track) != embedded {
                throw JellyfinMovieTrackFailure.subtitleUnavailable
            }
        }
    }

    private func approveJellyfinEpisodeExternalText(_ track: PlaybackSubtitleTrack, audio: JellyfinMovieNativeAudio?,
                                              sourceID: String) async throws {
        let path = baseURL.appending(component: "Users").appending(component: request.userID)
            .appending(component: "Items").appending(component: request.itemID)
        let url = path.appending(queryItems: [URLQueryItem(name: "Fields", value: "MediaSources")])
        var approval = URLRequest(url: url)
        approval.setValue(request.authorization, forHTTPHeaderField: "Authorization")
        approval.setValue("application/json", forHTTPHeaderField: "Accept")
        let item: MediaItem
        do {
            let (bytes, response) = try await MediaServer.stream(for: approval, allowsRedirects: false)
            guard response.statusCode == 200, response.url == url else { throw JellyfinMovieTrackFailure.subtitleUnavailable }
            let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                             limit: 2 * 1_048_576, oversizedError: MediaServerError.invalidResponse)
            item = try JSONDecoder().decode(MediaItem.self, from: data)
        } catch {
            try Task.checkCancellation()
            throw JellyfinMovieTrackFailure.subtitleUnavailable
        }
        try Task.checkCancellation()
        guard item.id == request.itemID, item.type == "Episode", item.seriesID == request.episodeContext?.seriesID,
              let sources = item.mediaSources, sources.count == 1, let source = sources.first,
              source.id == sourceID, source.mediaInformation?.container?.uppercased() == "MP4",
              let format = track.jellyfinEpisodeStartupTextFormat,
              let rows = source.mediaInformation?.tracks.filter({ $0.id == track.id }), rows.count == 1,
              rows.first?.kind == .subtitle, rows.first?.isExternal == true,
              TextSubtitleFormat(codec: rows.first?.codec) == format,
              source.subtitleStreams?.tracks.filter({ $0.id == track.id }) == [track] else {
            throw JellyfinMovieTrackFailure.subtitleUnavailable
        }
        if let audio {
            let tracks = source.mediaInformation?.tracks.filter { $0.id == audio.index } ?? []
            guard tracks.count == 1, tracks.first.flatMap(JellyfinMovieNativeAudio.init) == audio else {
                throw JellyfinMovieTrackFailure.audioUnavailable
            }
        }
    }
    #endif

    private func send(_ url: URL, method: String = "GET", body: [String: Any]? = nil, timeout: TimeInterval = 15,
                      exactResponse: Bool = false, refusesRedirects: Bool = false) async throws -> Data {
        var http = URLRequest(url: url, timeoutInterval: timeout)
        http.httpMethod = method
        http.setValue(request.authorization, forHTTPHeaderField: "Authorization")
        http.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            http.setValue("application/json", forHTTPHeaderField: "Content-Type")
            http.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if refusesRedirects {
            let (responseBody, response) = try await MediaServer.stream(for: http, allowsRedirects: false)
            guard response.url == url, (200..<300).contains(response.statusCode) else {
                throw PlaybackFailure("Jellyfin didn’t confirm retirement of the playback stream.")
            }
            return try await MediaServer.readBoundedBody(responseBody, expectedLength: response.expectedContentLength,
                                                         limit: 1_048_576, oversizedError: MediaServerError.invalidResponse)
        }
        let (data, response) = try await transport(http)
        guard !exactResponse || response.url == url else {
            throw PlaybackFailure("The server redirected the recording request.")
        }
        guard (200..<300).contains(response.statusCode) else {
            throw PlaybackFailure("The server returned HTTP \(response.statusCode) while preparing playback.")
        }
        return data
    }

    private func resolveServerURL(_ path: String) throws -> URL {
        guard let relative = URLComponents(string: path) else {
            throw PlaybackFailure("The server provided an invalid stream address.")
        }
        if let absolute = relative.url, relative.scheme != nil || relative.host != nil {
            return absolute
        }
        guard var result = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw PlaybackFailure("The server provided an invalid stream address.")
        }
        let basePath = result.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let streamPath = relative.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let includesBase = streamPath == basePath || streamPath.hasPrefix(basePath + "/")
        result.percentEncodedPath = "/" + ([includesBase ? "" : basePath, streamPath].filter { !$0.isEmpty }).joined(separator: "/")
        result.percentEncodedQuery = relative.percentEncodedQuery
        guard let url = result.url else { throw PlaybackFailure("The server provided an invalid stream address.") }
        return url
    }

    private struct PlaybackInfo: Decodable {
        let sources: [Source]
        let sessionID: String?
        let errorCode: String?

        enum CodingKeys: String, CodingKey {
            case sources = "MediaSources"
            case sessionID = "PlaySessionId"
            case errorCode = "ErrorCode"
        }
    }

    private struct Source: Decodable {
        let id: String
        let supportsDirectPlay: Bool?
        let supportsDirectStream: Bool?
        let directStreamURL: String?
        let transcodingURL: String?
        let liveStreamID: String?
        let runtimeTicks: Int64?
        let isInfiniteStream: Bool?
        let requiresOpening: Bool?
        let mediaStreams: PlaybackSubtitleTrack.MediaStreams?
        let information: PlaybackInformation.Source

        enum CodingKeys: String, CodingKey {
            case id = "Id"
            case supportsDirectPlay = "SupportsDirectPlay"
            case supportsDirectStream = "SupportsDirectStream"
            case directStreamURL = "DirectStreamUrl"
            case transcodingURL = "TranscodingUrl"
            case liveStreamID = "LiveStreamId"
            case runtimeTicks = "RunTimeTicks"
            case isInfiniteStream = "IsInfiniteStream", requiresOpening = "RequiresOpening"
            case mediaStreams = "MediaStreams"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            supportsDirectPlay = try fields.decodeIfPresent(Bool.self, forKey: .supportsDirectPlay)
            supportsDirectStream = try fields.decodeIfPresent(Bool.self, forKey: .supportsDirectStream)
            directStreamURL = try fields.decodeIfPresent(String.self, forKey: .directStreamURL)
            transcodingURL = try fields.decodeIfPresent(String.self, forKey: .transcodingURL)
            liveStreamID = try fields.decodeIfPresent(String.self, forKey: .liveStreamID)
            runtimeTicks = try fields.decodeIfPresent(Int64.self, forKey: .runtimeTicks)
            isInfiniteStream = try fields.decodeIfPresent(Bool.self, forKey: .isInfiniteStream)
            requiresOpening = try fields.decodeIfPresent(Bool.self, forKey: .requiresOpening)
            mediaStreams = try fields.decodeIfPresent(PlaybackSubtitleTrack.MediaStreams.self, forKey: .mediaStreams)
            information = try PlaybackInformation.Source(from: decoder)
        }
    }

    private struct Segments: Decodable {
        let items: [Segment]

        enum CodingKeys: String, CodingKey {
            case items = "Items"
        }
    }

    private static func negotiationProfile(allowsMatroska: Bool, offersOptimizedHLS: Bool,
                                           encodesJellyfinBitmap: Bool) -> [String: Any] {
        var profile = deviceProfile
        if allowsMatroska {
            var directPlay = profile["DirectPlayProfiles"] as? [[String: String]] ?? []
            directPlay.append(["Container": "mkv", "Type": "Video", "VideoCodec": "h264", "AudioCodec": "aac"])
            profile["DirectPlayProfiles"] = directPlay
        }
        if offersOptimizedHLS || encodesJellyfinBitmap {
            var routes = profile["TranscodingProfiles"] as? [[String: Any]] ?? []
            routes.insert([
                "Container": "mp4", "Type": "Video", "Protocol": "hls", "Context": "Streaming",
                "VideoCodec": encodesJellyfinBitmap ? "h264" : "h264,hevc",
                "AudioCodec": encodesJellyfinBitmap ? "aac" : "aac,ac3,eac3",
                "MaxAudioChannels": encodesJellyfinBitmap ? "2" : "8",
                "MinSegments": 1, "SegmentLength": 3, "CopyTimestamps": false
            ], at: 0)
            profile["TranscodingProfiles"] = routes
        }
        if offersOptimizedHLS {
            // Jellyfin can strip the unsupported dual-layer Dolby Vision metadata
            // while copying its compatible HEVC HDR10 base layer into HLS.
            profile["CodecProfiles"] = [[
                "Type": "Video", "Codec": "hevc", "Conditions": [[
                    "Condition": "EqualsAny", "Property": "VideoRangeType",
                    "Value": "SDR|HDR10|HLG|DOVI|DOVIWithHDR10|DOVIWithHLG", "IsRequired": false
                ]]
            ]]
        }
        return profile
    }

    private static let nativeVideoContainers = ["mp4", "m4v", "mov"]

    private static let deviceProfile: [String: Any] = [
        "Name": "Moonfin Native",
        "MaxStreamingBitrate": 120_000_000,
        "MaxStaticBitrate": 150_000_000,
        "MusicStreamingTranscodingBitrate": 384_000,
        "DirectPlayProfiles": [
            [
                "Container": nativeVideoContainers.joined(separator: ","),
                "Type": "Video",
                "VideoCodec": "h264,hevc",
                "AudioCodec": "aac,mp3,ac3,eac3,alac"
            ],
            [
                "Container": "mp3,m4a,m4b,aac,flac,alac,wav",
                "Type": "Audio"
            ]
        ],
        "TranscodingProfiles": [
            [
                "Container": "ts", "Type": "Video", "Protocol": "hls",
                "Context": "Streaming", "VideoCodec": "h264", "AudioCodec": "aac",
                "MaxAudioChannels": "2", "MinSegments": 1, "SegmentLength": 3,
                "BreakOnNonKeyFrames": true
            ],
            [
                "Container": "aac", "Type": "Audio", "Protocol": "hls",
                "Context": "Streaming", "AudioCodec": "aac", "MaxAudioChannels": "2"
            ]
        ],
        "SubtitleProfiles": [
            ["Format": "vtt", "Method": "External"],
            ["Format": "webvtt", "Method": "External"],
            ["Format": "srt", "Method": "External"],
            ["Format": "subrip", "Method": "External"],
            ["Format": "mov_text", "Method": "Embed"],
            ["Format": "pgs", "Method": "Encode"],
            ["Format": "dvdsub", "Method": "Encode"],
            ["Format": "ass", "Method": "Encode"]
        ]
    ]
}

struct PlaybackFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }
}

enum JellyfinMovieTrackFailure: LocalizedError {
    case subtitleUnavailable
    case audioUnavailable
    case unusedEncoder

    var errorDescription: String? {
        switch self {
        case .subtitleUnavailable: String(localized: "The selected subtitle is unavailable.")
        case .audioUnavailable: String(localized: "The selected audio track is unavailable.")
        case .unusedEncoder: String(localized: "Jellyfin did not confirm the unused playback session ended.")
        }
    }
}
