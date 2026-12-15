import AVFoundation
import Foundation

struct PlexStreamClient {
    typealias Transport = (URLRequest) async throws -> Data
    typealias DurationProbe = (URL) async throws -> Double

    private static let videoProfile =
        "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264&audioCodec=aac)"
    private static let audioProfile =
        "add-transcode-target(type=musicProfile&context=streaming&protocol=hls&container=mpegts&audioCodec=aac)"
    // Plex's translation of the Chromecast receiver profile in the cross-platform player.
    private static let chromecastProfile = [
        "add-settings(DirectPlayStreamSelection=true)",
        "add-direct-play-profile(type=videoProfile&container=mp4&videoCodec=h264&audioCodec=aac,mp3)",
        "add-direct-play-profile(type=videoProfile&container=webm&videoCodec=vp8,vp9&audioCodec=vorbis,opus)",
        "add-limitation(scope=videoCodec&scopeName=h264&type=match&name=video.profile&list=high|main|baseline|constrained baseline)",
        "add-limitation(scope=videoCodec&scopeName=h264&type=upperBound&name=video.level&value=41)",
        "add-limitation(scope=videoCodec&scopeName=h264&type=upperBound&name=video.width&value=1920)",
        "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264&audioCodec=aac,mp3)",
    ].joined(separator: "+")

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

    private static let trackPreferences = PlexHLSTrackPreferenceGate()

    func resolve(_ playback: PlaybackRequest, forceTranscoding: Bool, initialTime: Double? = nil) async throws -> PlaybackServer.Stream {
        let transcode = forceTranscoding || playback.maxStreamingBitrate != nil
        if playback.requiredPlexDirectSplitEpisode != nil, transcode { throw Self.unverifiedDirectSplitEpisode }
        if playback.requiredPlexNextUpAudio != nil || playback.requiredPlexNextUpSidecar != nil
            || playback.requiredPlexNextUpEmbedded != nil {
            guard let file = playback.requiredPlexNextUpFile, hasVerifiedCappedEpisodeScope(playback) else {
                throw PlaybackFailure(playback.requiredPlexNextUpAudio != nil
                    ? String(localized: "Plex couldn’t verify the selected audio for this file.")
                    : String(localized: "Plex couldn’t confirm capped playback for this episode. Reopen the episode to play it."))
            }
            if playback.requiredPlexNextUpAudio != nil || playback.requiredPlexNextUpEmbedded != nil {
                return try await withTrackPreference(partID: file.part.partID) {
                    try await resolve(playback, transcode: true, initialTime: initialTime)
                }
            }
        }
        if let selection = playback.trackSelection, !selection.plexMultipartFiles.isEmpty,
           (playback.maxStreamingBitrate ?? 0) <= 0 {
            let requiresServerOff = selection.subtitles == .off && (transcode || selection.plexMultipartFiles.contains {
                !PlexCatalog.supportsNativeTracks(in: $0.key)
            })
            if requiresServerOff || selection.plexEmbeddedSubtitle?.requiresTranscoding == true
                || selection.plexSidecarSubtitle.map({ transcode || $0.requiresTranscoding }) == true {
                throw Self.multipartSubtitleRequiresCap
            }
            if transcode {
                if selection.plexEmbeddedSubtitle != nil {
                    throw PlaybackFailure(String(localized: "This split-file subtitle choice requires Direct Play or a Plex bitrate limit. Select Automatic subtitles and try again."))
                }
                throw PlaybackFailure(String(localized: "Plex can’t keep the selected split-file audio in this playback mode. Select Automatic audio and try again."))
            }
        }
        guard transcode, let selection = playback.trackSelection,
              selection.audioIndex != nil || selection.plexEmbeddedSubtitle != nil
                  || (!selection.plexMultipartFiles.isEmpty && (selection.subtitles == .off || selection.plexSidecarSubtitle != nil)),
              let partID = selection.plexPartID, partID > 0 else {
            return try await resolve(playback, transcode: transcode, initialTime: initialTime)
        }
        return try await withTrackPreference(partID: partID) {
            try await resolve(playback, transcode: true, initialTime: initialTime)
        }
    }

    private func hasVerifiedCappedEpisodeScope(_ playback: PlaybackRequest) -> Bool {
        (playback.maxStreamingBitrate ?? 0) > 0 && hasVerifiedEpisodeScope(playback)
    }

    private func hasVerifiedEpisodeScope(_ playback: PlaybackRequest) -> Bool {
        playback.serverKind == .plex && playback.serverURL == baseURL && playback.deviceID == deviceID
            && playback.accessToken == token && !token.isEmpty && playback.accountID?.isEmpty == false
            && !playback.userID.isEmpty && playback.localURL == nil && playback.episodeContext != nil
            && playback.isEpisode && !playback.isAudio && !playback.isLive && playback.trackSelection?.isExplicit != true
    }

    private func withTrackPreference(partID: Int, resolve: () async throws -> PlaybackServer.Stream) async throws -> PlaybackServer.Stream {
        let key = PlexHLSTrackPreferenceGate.Key(server: baseURL, partID: partID)
        guard await Self.trackPreferences.claim(key) else {
            throw PlaybackFailure(String(localized: "Plex is already verifying tracks for this title. Try again after the first attempt finishes."))
        }
        do {
            let stream = try await resolve()
            await Self.trackPreferences.release(key)
            return stream
        } catch {
            await Self.trackPreferences.release(key)
            throw error
        }
    }

    private func resolve(_ playback: PlaybackRequest, transcode: Bool, initialTime: Double?) async throws -> PlaybackServer.Stream {
        try Task.checkCancellation()
        let data = try await send(PlexCatalog.route(for: .detail(playback.itemID)))
        let requestedPosition = initialTime ?? Double(playback.resumeTicks) / 10_000_000
        let session = UUID().uuidString
        if let required = playback.requiredPlexNextUpFile {
            guard !transcode || (playback.maxStreamingBitrate ?? 0) > 0,
                  playback.isEpisode, let context = playback.episodeContext,
                  let media = try? PlexCatalog.decodePlayback(data, preferredID: required.sourceID,
                                                               preplayItemID: playback.itemID, episodeSeriesID: context.seriesID),
                  PlexDirectEpisodeFile(media: media) == required, let part = media.parts.first else {
                throw PlaybackFailure(String(localized: "The Plex episode file changed. Reopen the episode to play it."))
            }
            var audioChoice: PlexPreplayAudio.Choice?
            if let carried = playback.requiredPlexNextUpAudio,
               let availableAudio = part.preplayAudio, availableAudio.hasMultipleTracks {
                let candidates = availableAudio.choices.compactMap { choice in
                    PlaybackEpisodeTrackIdentity(language: choice.language, title: choice.title).map { (id: choice, track: $0) }
                }
                audioChoice = carried.match(in: candidates)
            }
            if let identity = playback.requiredPlexNextUpEmbedded, let caption = PlexSubtitleStream.matchingFullEmbeddedChoice(identity, in: part) {
                let changedAudio: PlexPreplayAudio.Choice? = audioChoice.flatMap { $0.id == part.selectedAudioID ? nil : $0 }
                return try await resolvePart(0, of: media, playback: playback, logicalSessionID: session, transcode: true,
                                             preferredAudio: changedAudio, embeddedSubtitle: caption, requiresVerifiedCappedEpisode: true)
            }
            if let audioChoice {
                return try await resolveCappedAudio(audioChoice, in: media, playback: playback, logicalSessionID: session)
            }
            return try await resolvePart(0, of: media, playback: playback, logicalSessionID: session, transcode: transcode)
        }
        #if os(iOS)
        if let split = playback.requiredPlexDirectSplitEpisode ?? playback.plexSplitEpisode, !transcode {
            let scoped = try? await verifiedDirectSplitMetadata(data, playback: playback, split: split)
            try Task.checkCancellation()
            if let scoped, requestedPosition >= 0, let duration = scoped.runtime, requestedPosition < duration {
                return try await resolvePart(scoped.partIndex(at: requestedPosition), of: scoped, playback: playback,
                                             logicalSessionID: session, transcode: false, directSplitEpisode: split)
            }
        }
        #endif
        guard playback.requiredPlexDirectSplitEpisode == nil else { throw Self.unverifiedDirectSplitEpisode }
        if let split = playback.requiredPlexCappedSplitEpisode ?? playback.plexSplitEpisode,
           transcode, hasVerifiedCappedEpisodeScope(playback), let context = playback.episodeContext,
           playback.mediaSourceID == nil || playback.mediaSourceID == split.sourceID {
            let scoped = try? await playbackMetadata(data, sourceID: split.sourceID, preplayItemID: playback.itemID,
                                                     multipartFiles: split.files, episodeSeriesID: context.seriesID)
            try Task.checkCancellation()
            if let scoped, requestedPosition >= 0, let duration = scoped.runtime, requestedPosition < duration {
                return try await resolvePart(scoped.partIndex(at: requestedPosition), of: scoped, playback: playback,
                                             logicalSessionID: session, transcode: true, cappedSplitEpisode: split)
            }
        }
        guard playback.requiredPlexCappedSplitEpisode == nil else { throw Self.unverifiedCappedEpisode }
        if let selection = playback.trackSelection, selection.isExplicit {
            guard !playback.isAudio, !playback.isLive, let source = selection.sourceID,
                  source == playback.mediaSourceID, let partID = selection.plexPartID, partID > 0,
                  playback.serverKind == .plex, playback.serverURL == baseURL,
                  playback.deviceID == deviceID, playback.accessToken == token else {
                throw PlaybackFailure("Plex could not confirm the requested tracks for this version.")
            }
            if !selection.plexMultipartFiles.isEmpty {
                let media = try await playbackMetadata(data, sourceID: source, preplayItemID: playback.itemID,
                                                       multipartFiles: selection.plexMultipartFiles)
                return try await resolveMultipartPart(media.partIndex(at: requestedPosition), of: media, selection: selection,
                                                           playback: playback, logicalSessionID: session, transcode: transcode)
            }
            let media = try PlexCatalog.decodePlayback(data, preferredID: source, preplayItemID: playback.itemID)
            guard let part = media.parts.first, part.id == partID, let address = URLComponents(string: part.key),
                  address.query == nil, address.path.hasPrefix("/library/parts/\(partID)/") else {
                throw PlaybackFailure("Plex did not return the selected media file.")
            }
            let embeddedSubtitle = selection.plexEmbeddedSubtitle
            if let embeddedSubtitle {
                guard selection.subtitles == .track(embeddedSubtitle.id),
                      PlexSubtitleStream.preplayEmbeddedChoice(id: embeddedSubtitle.id, partKey: part.key,
                                                              streams: part.subtitles) == embeddedSubtitle else {
                    throw PlaybackFailure("The selected embedded Plex caption is unavailable for this version. Select Automatic subtitles and try again.")
                }
                if embeddedSubtitle.requiresTranscoding {
                    _ = try PlexCatalog.url(base: baseURL, path: part.key)
                    guard transcode else {
                        throw PlaybackFailure("The selected Plex caption requires transcoding.")
                    }
                }
            }
            let preferredAudio: PlexPreplayAudio.Choice?
            if let audioID = selection.audioIndex {
                guard let requested = selection.plexAudioChoice, requested.id == audioID,
                      part.preplayAudio?.hasMultipleTracks == true, part.preplayAudio?.choices.contains(requested) == true else {
                    throw PlaybackFailure("The selected Plex audio is unavailable for this version. Select Automatic audio and try again.")
                }
                preferredAudio = requested
            } else {
                preferredAudio = nil
            }
            let localSubtitle = selection.subtitles == .automatic ? nil : selection.subtitles
            return try await resolvePart(0, of: media, playback: playback, logicalSessionID: session,
                                         transcode: transcode, localSubtitleChoice: localSubtitle, preferredAudio: preferredAudio,
                                         embeddedSubtitle: embeddedSubtitle)
        }
        let media = try await playbackMetadata(data, sourceID: playback.mediaSourceID)
        return try await resolvePart(media.partIndex(at: requestedPosition), of: media, playback: playback,
                                     logicalSessionID: session, transcode: transcode)
    }

    func resolveForChromecast(_ playback: PlaybackRequest) async throws -> PlaybackServer.Stream {
        guard playback.canOfferGoogleCast, playback.serverKind == .plex, playback.serverURL == baseURL,
              playback.deviceID == deviceID, playback.accessToken == token else {
            throw PlaybackFailure("The Chromecast request doesn’t match the current Plex server authorization.")
        }
        let data = try await send(PlexCatalog.route(for: .detail(playback.itemID)))
        let media = try PlexCatalog.decodePlayback(data, preferredID: playback.mediaSourceID, castItemID: playback.itemID)
        guard let part = media.parts.first, let partID = part.id, partID > 0,
              let address = URLComponents(string: part.key), address.query == nil,
              address.path.hasPrefix("/library/parts/\(partID)/") else {
            throw PlaybackFailure("Plex did not supply the selected media file.")
        }
        let original = try PlexCatalog.url(base: baseURL, path: part.key, query: identity, token: token)
        let subtitle = part.subtitles.first(where: \.selected)
        guard subtitle == nil || subtitle?.burnedTrack != nil else {
            throw PlaybackFailure("Plex can’t render the selected subtitle on Chromecast.")
        }

        let sessionID = UUID().uuidString
        let runtime = media.runtime ?? playback.runtimeTicks.map { Double($0) / 10_000_000 }
        let selectedFile = media.sourceID
        let prefix = Self.transcoder(isAudio: false)
        let bitrate = ChromecastDeviceProfile.bitrate(playback.maxStreamingBitrate)
        let encoderQuery = transcodeQuery(itemID: playback.itemID, mediaIndex: media.mediaIndex, isAudio: false,
                                         sessionID: sessionID, bitrate: bitrate, burnSubtitle: subtitle != nil)
            .map { item in
                if item.name == "X-Plex-Client-Profile-Extra" { return URLQueryItem(name: item.name, value: Self.chromecastProfile) }
                return item
            }
        // Plex pins the first decision for a session. Probe capabilities before allocating the encoder.
        let probe = encoderQuery.filter { !["session", "X-Plex-Session-Identifier"].contains($0.name) }.map { item in
            if item.name == "directPlay" { return URLQueryItem(name: item.name, value: "1") }
            if item.name == "subtitles" { return URLQueryItem(name: item.name, value: "none") }
            return item
        }
        let probeData = try await send(PlexCatalog.Route(path: prefix + "/decision", query: probe))
        let decision = try Self.receiverDecision(probeData, itemID: playback.itemID, version: selectedFile, partID: partID)
        if decision == "directplay", subtitle == nil, ["mp4", "m4v", "webm"].contains(original.pathExtension.lowercased()) {
            return PlaybackServer.Stream(url: original, sourceID: selectedFile, sessionID: sessionID, liveStreamID: nil,
                                         runtime: runtime, method: "DirectPlay", plexMedia: media)
        }
        do {
            let response = try await send(PlexCatalog.Route(path: prefix + "/decision", query: encoderQuery))
            guard try Self.receiverDecision(response, itemID: playback.itemID, version: selectedFile, partID: partID) == "transcode" else {
                throw PlaybackFailure("Plex did not confirm the Chromecast encoder.")
            }
            if let burned = subtitle?.burnedTrack {
                try verifyTranscodingDecision(response, partID: partID, subtitleID: burned.id)
            }
            let url = try PlexCatalog.url(base: baseURL, path: prefix + "/start.m3u8", query: encoderQuery, token: token)
            return PlaybackServer.Stream(url: url, sourceID: selectedFile, sessionID: sessionID, liveStreamID: nil,
                                         runtime: runtime, method: "Transcode", plexMedia: media, encoderSessionID: sessionID)
        } catch {
            await stopEncoder(sessionID, isAudio: false)
            throw error
        }
    }

    private static func receiverDecision(_ response: Data, itemID: String, version: String?, partID: Int,
                                         partIDs: [Int]? = nil,
                                         capped: (sessionID: String, maxVideoBitrate: Int, savedAudioID: Int?)? = nil,
                                         failure: String = "Plex couldn’t prepare this version for Chromecast.") throws -> String {
        func matches(_ field: Any?, _ expected: String?) -> Bool {
            guard let field else { return true }
            let id = (field as? String) ?? (field as? Int).map(String.init)
            return id != nil && id == expected
        }
        func single(_ value: Any?) -> [String: Any]? {
            guard let entries = value as? [[String: Any]], entries.count == 1 else { return nil }
            return entries.first
        }
        guard let root = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              let container = root["MediaContainer"] as? [String: Any],
              let item = single(container["Metadata"]), matches(item["ratingKey"], itemID),
              let media = single(item["Media"]), matches(media["id"], version) else {
            throw PlaybackFailure(failure)
        }
        let part: [String: Any]
        if let partIDs {
            guard item["ratingKey"] != nil, media["id"] != nil, version != nil,
                  let rows = media["Part"] as? [[String: Any]], rows.count == partIDs.count,
                  zip(rows, partIDs).allSatisfy({ $0.0["id"] != nil && matches($0.0["id"], String($0.1)) }) else {
                throw PlaybackFailure(failure)
            }
            let active = rows.filter { $0["selected"] as? Bool == true }
            guard active.count == 1, let selected = active.first, matches(selected["id"], String(partID)) else {
                throw PlaybackFailure(failure)
            }
            part = selected
        } else {
            guard let selected = single(media["Part"]), matches(selected["id"], String(partID)) else {
                throw PlaybackFailure(failure)
            }
            part = selected
        }
        guard let decision = part["decision"] as? String, ["directplay", "transcode"].contains(decision) else {
            throw PlaybackFailure(failure)
        }
        if let capped {
            func integer(_ field: Any?) -> Int? { (field as? Int) ?? (field as? String).flatMap(Int.init) }

            let streams = part["Stream"] as? [[String: Any]] ?? []
            let video = streams.filter { integer($0["streamType"]) == 1 }
            let audio = streams.filter { integer($0["streamType"]) == 2 && $0["selected"] as? Bool == true }
            let bitrate = integer(video.first?["bitrate"])
            guard media["protocol"] as? String == "hls", container["resourceSession"] as? String == capped.sessionID,
                  video.count == 1, let bitrate, bitrate > 0, bitrate <= capped.maxVideoBitrate else {
                throw PlaybackFailure(failure)
            }
            if let saved = capped.savedAudioID {
                guard audio.count == 1, let id = audio.first?["id"], matches(id, String(saved)) else {
                    throw PlaybackFailure(failure)
                }
            }
        }
        return decision
    }

    static func confirmsCappedEpisodeDecision(_ response: Data, itemID: String, file: PlexDirectEpisodeFile,
                                              sessionID: String, bitrate: Int, savedAudioID: Int?) -> Bool {
        guard bitrate > 0, UUID(uuidString: sessionID) != nil else { return false }
        return (try? receiverDecision(response, itemID: itemID, version: file.sourceID,
                                      partID: file.part.partID, partIDs: [file.part.partID],
                                      capped: (sessionID, max(1, bitrate / 1_000), savedAudioID))) == "transcode"
    }

    static func confirmsCappedSplitEpisodeDecision(_ response: Data, itemID: String, split: PlexSplitEpisode,
                                                  index: Int, sessionID: String, bitrate: Int, savedAudioID: Int?) -> Bool {
        guard split.files.indices.contains(index), bitrate > 0, UUID(uuidString: sessionID) != nil else { return false }
        return (try? receiverDecision(response, itemID: itemID, version: split.sourceID, partID: split.files[index].partID,
                                      partIDs: split.files.map(\.partID),
                                      capped: (sessionID, max(1, bitrate / 1_000), savedAudioID))) == "transcode"
    }

    private func playbackMetadata(_ data: Data, sourceID: String?, preplayItemID: String? = nil,
                                  multipartFiles: [PlexPreplayFile] = [], episodeSeriesID: String? = nil) async throws -> PlexCatalog.Playable {
        do {
            return try PlexCatalog.decodePlayback(data, preferredID: sourceID, preplayItemID: preplayItemID,
                                                  multipartFiles: multipartFiles, episodeSeriesID: episodeSeriesID)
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
            return try PlexCatalog.decodePlayback(data, preferredID: sourceID, partDurations: durations,
                                                  preplayItemID: preplayItemID, multipartFiles: multipartFiles,
                                                  episodeSeriesID: episodeSeriesID)
        }
    }

    #if os(iOS)
    private func verifiedDirectSplitMetadata(_ data: Data, playback: PlaybackRequest,
                                             split: PlexSplitEpisode) async throws -> PlexCatalog.Playable? {
        guard playback.maxStreamingBitrate == nil, hasVerifiedEpisodeScope(playback), split.supportsNativeTracks,
              playback.mediaSourceID == nil || playback.mediaSourceID == split.sourceID,
              let context = playback.episodeContext else { return nil }
        return try await playbackMetadata(data, sourceID: split.sourceID, preplayItemID: playback.itemID,
                                          multipartFiles: split.files, episodeSeriesID: context.seriesID)
    }
    #endif

    func resolvePart(_ index: Int, of stream: PlaybackServer.Stream, playback: PlaybackRequest) async throws -> PlaybackServer.Stream {
        guard let previous = stream.plexMedia, let sessionID = stream.sessionID else {
            throw PlaybackFailure("The server did not provide the selected media part.")
        }
        #if os(iOS)
        if let split = stream.verifiedDirectSplitEpisode {
            if let data = try? await send(PlexCatalog.route(for: .detail(playback.itemID))),
               let fresh = try? await verifiedDirectSplitMetadata(data, playback: playback, split: split),
               fresh.runtime == previous.runtime, fresh.parts.map(\.offset) == previous.parts.map(\.offset) {
                try Task.checkCancellation()
                return try await resolvePart(index, of: fresh, playback: playback, logicalSessionID: sessionID,
                                             transcode: false, directSplitEpisode: split)
            }
            try Task.checkCancellation()
            guard playback.requiredPlexDirectSplitEpisode == nil else { throw Self.unverifiedDirectSplitEpisode }
            return try await resolvePart(index, of: previous, playback: playback, logicalSessionID: sessionID, transcode: false)
        }
        #endif
        if let split = stream.verifiedCappedSplitEpisode {
            guard hasVerifiedCappedEpisodeScope(playback), let context = playback.episodeContext else {
                throw Self.unverifiedCappedEpisode
            }
            let data = try await send(PlexCatalog.route(for: .detail(playback.itemID)))
            let fresh = try await playbackMetadata(data, sourceID: split.sourceID, preplayItemID: playback.itemID,
                                                   multipartFiles: split.files, episodeSeriesID: context.seriesID)
            guard fresh.runtime == previous.runtime, fresh.parts.map(\.offset) == previous.parts.map(\.offset) else {
                throw Self.unverifiedCappedEpisode
            }
            return try await resolvePart(index, of: fresh, playback: playback, logicalSessionID: sessionID,
                                         transcode: true, cappedSplitEpisode: split)
        }
        guard let selection = playback.trackSelection, !selection.plexMultipartFiles.isEmpty else {
            return try await resolvePart(index, of: previous, playback: playback, logicalSessionID: sessionID,
                                         transcode: stream.method == "Transcode")
        }
        guard let sourceID = selection.sourceID, sourceID == previous.sourceID else {
            throw PlaybackFailure(String(localized: "The Plex files changed. Reopen the title and choose tracks again."))
        }
        let transcode = stream.method == "Transcode"
        func resolveFreshPart() async throws -> PlaybackServer.Stream {
            try Task.checkCancellation()
            let data = try await send(PlexCatalog.route(for: .detail(playback.itemID)))
            let media = try await playbackMetadata(data, sourceID: sourceID, preplayItemID: playback.itemID,
                                                   multipartFiles: selection.plexMultipartFiles)
            guard media.runtime == previous.runtime, media.parts.map(\.offset) == previous.parts.map(\.offset) else {
                throw PlaybackFailure(String(localized: "The Plex files changed. Reopen the title and choose tracks again."))
            }
            return try await resolveMultipartPart(index, of: media, selection: selection, playback: playback,
                                                       logicalSessionID: sessionID, transcode: transcode)
        }
        if transcode {
            // The original file in the draft scopes both the initial preference check and later part switches.
            guard (playback.maxStreamingBitrate ?? 0) > 0, let partID = selection.plexPartID, partID > 0 else {
                throw Self.unverifiedMultipartAudio
            }
            return try await withTrackPreference(partID: partID, resolve: resolveFreshPart)
        }
        return try await resolveFreshPart()
    }

    private static var multipartSubtitleRequiresCap: PlaybackFailure {
        PlaybackFailure(String(localized: "These subtitles require a Plex streaming quality limit. Set Maximum Streaming Quality or choose Automatic subtitles and try again."))
    }

    private static var unverifiedDirectSplitEpisode: PlaybackFailure {
        PlaybackFailure(String(localized: "The Plex episode file changed. Reopen the episode to play it."))
    }

    private static var unverifiedCappedEpisode: PlaybackFailure {
        PlaybackFailure(String(localized: "Plex couldn’t confirm capped playback for this episode. Reopen the episode to play it."))
    }

    private static var unverifiedMultipartAudio: PlaybackFailure {
        PlaybackFailure(String(localized: "Plex could not verify the selected audio across these files. Select Automatic audio and try again."))
    }

    private static func unverifiedMultipartEncoder(hasCaptionChoice: Bool) -> PlaybackFailure {
        PlaybackFailure(hasCaptionChoice
            ? String(localized: "Plex couldn’t verify the chosen subtitles and audio for this file. Select Automatic subtitles and try again.")
            : String(localized: "Plex couldn’t verify the selected audio and saved captions for this file. Select Automatic audio and try again."))
    }

    private func resolveMultipartPart(_ index: Int, of media: PlexCatalog.Playable, selection: PlaybackTrackSelection,
                                      playback: PlaybackRequest, logicalSessionID: String,
                                      transcode: Bool) async throws -> PlaybackServer.Stream {
        guard media.parts.indices.contains(index) else {
            throw PlaybackFailure(String(localized: "The Plex files changed. Reopen the title and choose tracks again."))
        }
        let part = media.parts[index]
        let audio: PlexPreplayAudio.Choice?
        if let audioIndex = selection.audioIndex {
            guard let requested = selection.plexAudioChoice, requested.id == audioIndex,
                  let available = PlexPreplayAudio.splitVersion(media.parts.map {
                      (PlexPreplayFile(partID: $0.id, key: $0.key), $0.preplayAudio)
                  }), available.files == selection.plexMultipartFiles,
                  available.partID == selection.plexPartID, available.choices.contains(requested),
                  let selected = part.preplayAudio?.choices.first(where: { $0.language == requested.language }) else {
                throw Self.unverifiedMultipartAudio
            }
            audio = selected
        } else {
            audio = nil
        }

        let subtitle: PlexPreplayCaptions.Choice?
        let localSubtitles: PlaybackSubtitleChoice?
        switch selection.subtitles {
        case .automatic:
            subtitle = nil
            localSubtitles = nil
        case .off:
            subtitle = nil
            localSubtitles = .off
        case .track(let id):
            guard let requested = selection.plexEmbeddedSubtitle ?? selection.plexSidecarSubtitle, requested.id == id,
                  requested.isEmbedded == (selection.plexSidecarSubtitle == nil),
                  let available = PlexPreplayCaptions.splitVersion(media.parts.map {
                      (PlexPreplayFile(partID: $0.id, key: $0.key), $0.subtitles)
                  }), available.files == selection.plexMultipartFiles,
                  available.partID == selection.plexPartID, available.choices.contains(requested),
                  let id = part.id,
                  let selected = PlexSubtitleStream.preplayCaptions(partID: id, partKey: part.key, streams: part.subtitles,
                                                                   forSplit: true)?.matchingSplitTrack(requested) else {
                throw PlaybackFailure(String(localized: "Plex could not verify the selected subtitles across these files. Select Automatic subtitles and try again."))
            }
            guard transcode || !selected.requiresTranscoding else { throw Self.multipartSubtitleRequiresCap }
            subtitle = selected
            localSubtitles = .track(selected.id)
        }
        return try await resolvePart(index, of: media, playback: playback, logicalSessionID: logicalSessionID,
                                     transcode: transcode, localSubtitleChoice: localSubtitles,
                                     preferredAudio: audio, embeddedSubtitle: subtitle?.isEmbedded == true ? subtitle : nil,
                                     splitSidecar: subtitle?.isEmbedded == false ? subtitle : nil)
    }

    func resolvePart(_ index: Int, of media: PlexCatalog.Playable, playback: PlaybackRequest,
                     logicalSessionID: String, transcode: Bool, replacementEncoderID: String? = nil,
                     localSubtitleChoice: PlaybackSubtitleChoice? = nil,
                     preferredAudio: PlexPreplayAudio.Choice? = nil,
                     embeddedSubtitle: PlexPreplayCaptions.Choice? = nil,
                     splitSidecar: PlexPreplayCaptions.Choice? = nil,
                     requiresVerifiedCappedEpisode: Bool = false,
                     cappedSplitEpisode: PlexSplitEpisode? = nil,
                     directSplitEpisode: PlexSplitEpisode? = nil) async throws -> PlaybackServer.Stream {
        guard media.parts.indices.contains(index) else {
            throw PlaybackFailure("Plex did not provide the selected media part.")
        }
        let part = media.parts[index]
        let multipart = media.parts.count > 1
        let activeSubtitle = playback.isAudio || localSubtitleChoice != nil ? nil : part.subtitles.first(where: \.selected)
        let externalSubtitles = playback.isAudio ? [] : PlexSubtitleStream.externalTracks(part.subtitles, baseURL: baseURL)
        let preferredSubtitle: Int?
        if embeddedSubtitle != nil {
            preferredSubtitle = nil
        } else if case .track(let id) = localSubtitleChoice {
            guard let verified = PlexSubtitleStream.preplayTrack(id: id, streams: part.subtitles), externalSubtitles.contains(verified) else {
                throw PlaybackFailure("The selected Plex text subtitle is unavailable for this version.")
            }
            preferredSubtitle = verified.id
        } else {
            preferredSubtitle = externalSubtitles.first(where: { $0 == activeSubtitle?.track })?.id
        }
        let encoderCaption = transcode ? embeddedSubtitle : nil
        let encoderSubtitlesOff = transcode && multipart && localSubtitleChoice == .off
        let encoderSidecar = transcode ? splitSidecar : nil
        let requiresNoServerSubtitles = encoderSubtitlesOff || encoderSidecar != nil
        let verifiesSavedTracks = transcode && (preferredAudio != nil || encoderCaption != nil || requiresNoServerSubtitles)
        let splitFiles = playback.trackSelection?.plexMultipartFiles ?? []
        let verifiesSplitTracks = verifiesSavedTracks && !splitFiles.isEmpty
        let verifiedMedia: PlexCatalog.Playable
        if verifiesSavedTracks {
            verifiedMedia = try await verifyHLSTracks(audio: preferredAudio, caption: encoderCaption, media: media, index: index,
                                                     itemID: playback.itemID, localSubtitle: localSubtitleChoice,
                                                     splitFiles: splitFiles, sidecar: encoderSidecar)
        } else {
            verifiedMedia = media
        }
        // Each transcoder can stop independently while Plex keeps one movie timeline.
        let encoderID = replacementEncoderID ?? (transcode && multipart ? UUID().uuidString : nil)
        let requiresCappedEpisode = transcode && (playback.requiredPlexNextUpFile != nil || requiresVerifiedCappedEpisode)
        let requiresCappedSplit = playback.requiredPlexCappedSplitEpisode != nil
            || (cappedSplitEpisode != nil && replacementEncoderID != nil)
        var verifiedNextUpBitrate: Int?
        var verifiedCappedSplitEpisode: PlexSplitEpisode?
        var allowsCappedPlexSubtitleOff = false
        var nextUpPlexExternalSubtitle: PlaybackSubtitleTrack?
        var verifiedCappedPlexEmbeddedSubtitle: PlaybackEpisodeTrackIdentity?
        let url: URL
        if transcode {
            let prefix = Self.transcoder(isAudio: playback.isAudio)
            let query = transcodeQuery(itemID: playback.itemID, mediaIndex: verifiedMedia.mediaIndex, partIndex: index,
                                       isAudio: playback.isAudio, sessionID: encoderID ?? logicalSessionID,
                                       bitrate: playback.maxStreamingBitrate,
                                       burnSubtitle: encoderCaption != nil || activeSubtitle?.canBurn == true)
            do {
                let decision = try await send(PlexCatalog.Route(path: prefix + "/decision", query: query))
                if let split = cappedSplitEpisode, let encoderID, let bitrate = playback.maxStreamingBitrate,
                   Self.confirmsCappedSplitEpisodeDecision(decision, itemID: playback.itemID, split: split, index: index,
                                                            sessionID: encoderID, bitrate: bitrate, savedAudioID: part.selectedAudioID) {
                    let savedBurn = activeSubtitle?.canBurn == true ? activeSubtitle?.burnedTrack?.id : nil
                    if (try? verifyTranscodingDecision(decision, partID: split.files[index].partID,
                                                        subtitleID: savedBurn, requiresVideoTranscode: savedBurn != nil)) != nil {
                        verifiedCappedSplitEpisode = split
                    }
                }
                if requiresCappedSplit, verifiedCappedSplitEpisode == nil {
                    throw Self.unverifiedCappedEpisode
                }
                let verifiesCappedEpisode = requiresVerifiedCappedEpisode
                    || (playback.trackSelection?.isExplicit != true && encoderID == nil)
                if verifiesCappedEpisode, let bitrate = playback.maxStreamingBitrate, bitrate > 0, playback.isEpisode,
                   !playback.isAudio, !playback.isLive, let file = PlexDirectEpisodeFile(media: verifiedMedia),
                   Self.confirmsCappedEpisodeDecision(decision, itemID: playback.itemID, file: file,
                                                     sessionID: encoderID ?? logicalSessionID, bitrate: bitrate,
                                                     savedAudioID: verifiedMedia.parts[index].selectedAudioID) {
                    verifiedNextUpBitrate = bitrate
                }
                if requiresCappedEpisode, verifiedNextUpBitrate == nil {
                    throw PlaybackFailure(preferredAudio != nil && encoderCaption == nil
                        ? String(localized: "Plex couldn’t verify the selected audio for this file.")
                        : String(localized: "Plex couldn’t confirm capped playback for this episode. Reopen the episode to play it."))
                }
                let verifiedPart = verifiedMedia.parts[index]
                let savedCaptions = verifiedPart.subtitles.filter(\.selected)
                if verifiedNextUpBitrate != nil, let partID = verifiedPart.id, savedCaptions.count == 1,
                   let serverID = savedCaptions.first?.serverID,
                   let savedSidecar = PlexSubtitleStream.preplayTrack(id: serverID, streams: verifiedPart.subtitles),
                   savedSidecar.plexSource?.format == .subrip, savedSidecar.id == preferredSubtitle {
                    do {
                        try verifyTranscodingDecision(decision, partID: partID, subtitleID: nil, requiresNoServerSubtitles: true)
                        allowsCappedPlexSubtitleOff = true
                        if !playback.requiredPlexNextUpSubtitleOff, replacementEncoderID == nil,
                           playback.requiredPlexNextUpFile != nil, let identity = playback.requiredPlexNextUpSidecar,
                           !identity.isForced, let choice = PlexSubtitleStream.matchingEpisodeSRT(identity, in: verifiedPart.subtitles),
                           externalSubtitles.contains(choice) {
                            nextUpPlexExternalSubtitle = choice
                        }
                    } catch {
                        if playback.requiredPlexNextUpSubtitleOff, playback.requiredPlexNextUpFile != nil,
                           replacementEncoderID == nil { throw error }
                    }
                }
                if replacementEncoderID != nil || localSubtitleChoice != nil || verifiesSavedTracks, let partID = part.id {
                    if verifiesSavedTracks {
                        let failure = "Plex did not confirm the encoder for this file."
                        let requiredParts = verifiesSplitTracks ? splitFiles.map(\.partID) : nil
                        guard try Self.receiverDecision(decision, itemID: playback.itemID, version: verifiedMedia.sourceID,
                                                        partID: partID, partIDs: requiredParts, failure: failure) == "transcode" else {
                            throw PlaybackFailure(failure)
                        }
                    }
                    let cappedEmbedded: PlexPreplayCaptions.Choice?
                    if verifiedNextUpBitrate != nil, encoderCaption != nil || replacementEncoderID != nil,
                       let id = encoderCaption?.id ?? activeSubtitle?.burnedTrack?.id {
                        cappedEmbedded = PlexSubtitleStream.fullEmbeddedChoice(id: id, in: verifiedPart)
                    } else {
                        cappedEmbedded = nil
                    }
                    let expectedAudioID = encoderCaption != nil || requiresNoServerSubtitles || cappedEmbedded != nil
                        ? verifiedPart.selectedAudioID : preferredAudio?.id
                    try verifyTranscodingDecision(decision, partID: partID,
                                                  subtitleID: encoderCaption?.id ?? activeSubtitle?.burnedTrack?.id,
                                                  audioID: expectedAudioID, requiresVideoTranscode: encoderCaption != nil
                                                      || cappedEmbedded != nil || (verifiesSplitTracks && activeSubtitle?.burnedTrack != nil),
                                                  requiresNoServerSubtitles: requiresNoServerSubtitles)
                    verifiedCappedPlexEmbeddedSubtitle = cappedEmbedded?.embeddedIdentity
                }
                url = try PlexCatalog.url(base: baseURL, path: prefix + "/start.m3u8", query: query, token: token)
            } catch {
                if localSubtitleChoice != nil || verifiesSavedTracks || requiresCappedEpisode || cappedSplitEpisode != nil {
                    await stopEncoder(encoderID ?? logicalSessionID, isAudio: false)
                }
                try Task.checkCancellation()
                if verifiesSplitTracks {
                    throw Self.unverifiedMultipartEncoder(hasCaptionChoice: encoderCaption != nil || requiresNoServerSubtitles)
                }
                throw error
            }
        } else {
            url = try PlexCatalog.url(base: baseURL, path: part.key, query: identity, token: token)
        }
        let runtime = verifiedMedia.runtime ?? playback.runtimeTicks.map { Double($0) / 10_000_000 }
        return PlaybackServer.Stream(url: url, sourceID: verifiedMedia.sourceID, sessionID: logicalSessionID, liveStreamID: nil,
                                     runtime: runtime, method: transcode ? "Transcode" : "DirectPlay",
                                     externalSubtitles: externalSubtitles, preferredExternalSubtitle: preferredSubtitle,
                                     usesPlexPreplaySubtitle: localSubtitleChoice != nil && encoderCaption == nil && !encoderSubtitlesOff,
                                     preferredPlexAudio: transcode ? nil : preferredAudio,
                                     preferredPlexEmbeddedSubtitle: transcode ? nil : embeddedSubtitle,
                                     plexMedia: verifiedMedia, partIndex: index, encoderSessionID: encoderID,
                                     verifiedPlexNextUpBitrate: verifiedNextUpBitrate,
                                     verifiedCappedSplitEpisode: verifiedCappedSplitEpisode,
                                     verifiedDirectSplitEpisode: transcode ? nil : directSplitEpisode,
                                     allowsCappedPlexSubtitleOff: allowsCappedPlexSubtitleOff,
                                     nextUpPlexExternalSubtitle: nextUpPlexExternalSubtitle,
                                     verifiedCappedPlexEmbeddedSubtitle: verifiedCappedPlexEmbeddedSubtitle)
    }

    func replacingCappedAudio(_ choice: PlexPreplayAudio.Choice, in stream: PlaybackServer.Stream,
                              playback: PlaybackRequest) async throws -> PlaybackServer.Stream {
        let failure = PlaybackFailure(String(localized: "Plex couldn’t verify the selected audio for this file."))
        guard playback.serverKind == .plex, playback.serverURL == baseURL, playback.deviceID == deviceID,
              playback.accessToken == token, !token.isEmpty, playback.localURL == nil,
              playback.isEpisode, !playback.isAudio, !playback.isLive,
              let cap = stream.verifiedPlexNextUpBitrate, cap == playback.maxStreamingBitrate,
              stream.cappedPlexAudioChoices.contains(choice), let previous = stream.plexMedia,
              let original = stream.plexPart, choice.id != original.selectedAudioID,
              let file = PlexDirectEpisodeFile(media: previous), stream.sourceID == file.sourceID,
              let session = stream.sessionID, UUID(uuidString: session) != nil else { throw failure }

        return try await withTrackPreference(partID: file.part.partID) {
            let data = try await send(PlexCatalog.route(for: .detail(playback.itemID)))
            try Task.checkCancellation()
            let media = try PlexCatalog.decodePlayback(data, preferredID: file.sourceID, preplayItemID: playback.itemID,
                                                       episodeSeriesID: playback.episodeContext?.seriesID)
            guard PlexDirectEpisodeFile(media: media) == file, media.runtime == previous.runtime,
                  let part = media.parts.first, part.preplayAudio?.choices.contains(choice) == true,
                  part.subtitles.filter(\.selected).map(\.serverID) == original.subtitles.filter(\.selected).map(\.serverID) else {
                throw failure
            }
            return try await resolveCappedAudio(choice, in: media, playback: playback, logicalSessionID: session,
                                                replacementEncoderID: UUID().uuidString)
        }
    }

    private func resolveCappedAudio(_ choice: PlexPreplayAudio.Choice, in media: PlexCatalog.Playable,
                                    playback: PlaybackRequest, logicalSessionID: String,
                                    replacementEncoderID: String? = nil) async throws -> PlaybackServer.Stream {
        do {
            return try await resolvePart(0, of: media, playback: playback, logicalSessionID: logicalSessionID,
                                         transcode: true, replacementEncoderID: replacementEncoderID,
                                         preferredAudio: choice, requiresVerifiedCappedEpisode: true)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw PlaybackFailure(String(localized: "Plex couldn’t verify the selected audio for this file."))
        }
    }

    func replacingBurnedSubtitle(_ id: Int?, in stream: PlaybackServer.Stream,
                                  playback: PlaybackRequest) async throws -> PlaybackServer.Stream {
        guard !playback.isAudio, !playback.isLive, stream.method == "Transcode", var media = stream.plexMedia,
              let partID = stream.plexPart?.id, partID > 0, let logicalSessionID = stream.sessionID,
              !stream.burnedSubtitleTracks.isEmpty, id == nil || stream.burnedSubtitleTracks.contains(where: { $0.id == id }) else {
            throw PlaybackFailure("The selected server subtitle is unavailable for this media part.")
        }
        let part = stream.partIndex
        let encoderID = UUID().uuidString
        if let id, let current = stream.plexPart, stream.verifiedPlexNextUpBitrate == playback.maxStreamingBitrate,
           hasVerifiedCappedEpisodeScope(playback), let confirmedFile = PlexDirectEpisodeFile(media: media),
           let identity = PlexSubtitleStream.fullEmbeddedChoice(id: id, in: current)?.embeddedIdentity {
            return try await withTrackPreference(partID: partID) {
                let data = try await send(PlexCatalog.route(for: .detail(playback.itemID)))
                try Task.checkCancellation()
                guard let context = playback.episodeContext,
                      let fresh = try? PlexCatalog.decodePlayback(data, preferredID: confirmedFile.sourceID,
                                                                 preplayItemID: playback.itemID, episodeSeriesID: context.seriesID),
                      PlexDirectEpisodeFile(media: fresh) == confirmedFile, let freshPart = fresh.parts.first,
                      freshPart.selectedAudioID == current.selectedAudioID,
                      freshPart.subtitles.filter(\.selected).map(\.serverID) == current.subtitles.filter(\.selected).map(\.serverID),
                      let choice = PlexSubtitleStream.fullEmbeddedChoice(id: id, in: freshPart),
                      choice.embeddedIdentity == identity else {
                    throw PlaybackFailure(String(localized: "Plex could not verify the requested subtitle setting and audio for this file. Select Automatic subtitles and try again."))
                }
                return try await resolvePart(0, of: fresh, playback: playback, logicalSessionID: logicalSessionID,
                                             transcode: true, replacementEncoderID: encoderID, embeddedSubtitle: choice,
                                             requiresVerifiedCappedEpisode: true)
            }
        }

        let split = stream.verifiedCappedSplitEpisode
        try await setSubtitle(id, partID: partID)
        do {
            for index in media.parts[part].subtitles.indices {
                let serverID = media.parts[part].subtitles[index].serverID
                media.parts[part].subtitles[index].selected = id != nil && serverID == id
            }
            return try await resolvePart(part, of: media, playback: playback, logicalSessionID: logicalSessionID,
                                         transcode: true, replacementEncoderID: encoderID, cappedSplitEpisode: split)
        } catch {
            if split == nil { await stopEncoder(encoderID, isAudio: false) }
            await restoreSubtitleSelection(in: stream)
            throw error
        }
    }

    func restoreSubtitleSelection(in stream: PlaybackServer.Stream) async {
        guard let part = stream.plexPart, let partID = part.id, partID > 0 else { return }
        try? await setSubtitle(part.subtitles.first(where: \.selected)?.serverID, partID: partID)
    }

    private func verifyHLSTracks(audio: PlexPreplayAudio.Choice?, caption: PlexPreplayCaptions.Choice?,
                                 media: PlexCatalog.Playable, index: Int, itemID: String,
                                 localSubtitle: PlaybackSubtitleChoice?,
                                 splitFiles: [PlexPreplayFile], sidecar: PlexPreplayCaptions.Choice?) async throws -> PlexCatalog.Playable {
        let part = media.parts[index]
        let split = !splitFiles.isEmpty
        let turnsOff = split && localSubtitle == .off
        let failure = PlaybackFailure(caption == nil && !turnsOff && sidecar == nil
            ? String(localized: "Plex could not verify the audio choice for this file. Select Automatic audio and try again.")
            : String(localized: "Plex could not verify the requested subtitle setting and audio for this file. Select Automatic subtitles and try again."))
        let verifiedSplitDraft = localSubtitle == nil || turnsOff || sidecar != nil || caption.map {
            $0.splitIdentity != nil && localSubtitle == .track($0.id)
        } == true
        guard media.parts.count == 1 || (split && verifiedSplitDraft),
              let sourceID = media.sourceID, let partID = part.id, partID > 0,
              let savedAudio = part.selectedAudioID else { throw failure }
        if !split, caption == nil, audio?.id == savedAudio { return media }
        if split { _ = try PlexCatalog.url(base: baseURL, path: part.key) }
        let savedCaptions = part.subtitles.filter(\.selected).map(\.serverID)
        guard savedCaptions.count <= 1, !savedCaptions.contains(nil) else { throw failure }

        let expectedAudio = audio?.id ?? savedAudio
        let expectedCaptions: [Int?] = turnsOff ? [] : (caption.map { [$0.id] } ?? savedCaptions)
        if expectedAudio == savedAudio, expectedCaptions == savedCaptions { return media }

        var preferences = [URLQueryItem(name: "allParts", value: "0")]
        if let audio { preferences.append(URLQueryItem(name: "audioStreamID", value: String(audio.id))) }
        if let subtitleID = turnsOff ? 0 : caption?.id {
            preferences.append(URLQueryItem(name: "subtitleStreamID", value: String(subtitleID)))
        }
        try Task.checkCancellation()
        // Plex may have committed the selected tracks before a response was lost. Confirm them with a read.
        _ = try? await send(PlexCatalog.Route(path: "/library/parts/\(partID)", query: preferences, method: "PUT"))
        try Task.checkCancellation()
        let route = try PlexCatalog.route(for: .detail(itemID))
        guard let data = try? await send(route) else {
            try Task.checkCancellation()
            throw failure
        }
        try Task.checkCancellation()
        guard let confirmed = try? await playbackMetadata(data, sourceID: sourceID, preplayItemID: itemID,
                                                           multipartFiles: splitFiles),
              confirmed.parts.indices.contains(index) else { throw failure }
        try Task.checkCancellation()
        let updated = confirmed.parts[index]
        guard updated.id == partID, updated.key == part.key, updated.selectedAudioID == expectedAudio,
              updated.subtitles.filter(\.selected).map(\.serverID) == expectedCaptions else { throw failure }
        if let audio {
            guard let available = updated.preplayAudio, split || available.hasMultipleTracks,
                  available.choices.contains(audio) else { throw failure }
        }
        if split {
            guard confirmed.runtime == media.runtime, confirmed.parts.map(\.offset) == media.parts.map(\.offset) else { throw failure }
            for other in media.parts.indices where other != index {
                let original = media.parts[other]
                let current = confirmed.parts[other]
                guard current.selectedAudioID == original.selectedAudioID,
                      current.subtitles.filter(\.selected).map(\.serverID) ==
                          original.subtitles.filter(\.selected).map(\.serverID) else { throw failure }
            }
        }
        if let caption {
            guard PlexSubtitleStream.preplayEmbeddedChoice(id: caption.id, partKey: updated.key,
                                                           streams: updated.subtitles, forSplit: split) == caption else { throw failure }
        } else if let sidecar {
            let offered = PlexPreplayCaptions.splitVersion(confirmed.parts.map {
                (PlexPreplayFile(partID: $0.id, key: $0.key), $0.subtitles)
            })
            let selected = PlexSubtitleStream.preplayCaptions(partID: partID, partKey: updated.key, streams: updated.subtitles,
                                                             forSplit: true)?.matchingSplitTrack(sidecar)
            guard offered?.matchingSplitTrack(sidecar) != nil, selected == sidecar,
                  PlexSubtitleStream.preplayTrack(id: sidecar.id, streams: updated.subtitles)
                    == PlexSubtitleStream.preplayTrack(id: sidecar.id, streams: part.subtitles) else { throw failure }
        } else if case .track(let subtitleID) = localSubtitle {
            guard PlexSubtitleStream.preplayTrack(id: subtitleID, streams: updated.subtitles)
                    == PlexSubtitleStream.preplayTrack(id: subtitleID, streams: part.subtitles) else { throw failure }
        }
        return confirmed
    }

    private func setSubtitle(_ id: Int?, partID: Int) async throws {
        _ = try await send(PlexCatalog.Route(path: "/library/parts/\(partID)", query: [
            URLQueryItem(name: "subtitleStreamID", value: String(id ?? 0)),
            URLQueryItem(name: "allParts", value: "0")
        ], method: "PUT"))
    }

    private func verifyTranscodingDecision(_ data: Data, partID: Int, subtitleID: Int?, audioID: Int? = nil,
                                            requiresVideoTranscode: Bool = false,
                                            requiresNoServerSubtitles: Bool = false) throws {
        func integer(_ value: Any?) -> Int? {
            (value as? Int) ?? (value as? String).flatMap(Int.init)
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let container = root["MediaContainer"] as? [String: Any],
              let metadata = (container["Metadata"] as? [[String: Any]])?.first,
              let media = (metadata["Media"] as? [[String: Any]])?.first,
              let part = (media["Part"] as? [[String: Any]])?.first(where: { integer($0["id"]) == partID }),
              let decision = part["decision"] as? String, ["transcode", "copy", "directstream"].contains(decision) else {
            throw PlaybackFailure(audioID == nil ? "Plex could not prepare the selected subtitle stream."
                                               : "Plex could not verify the selected audio encoder.")
        }
        let streams = part["Stream"] as? [[String: Any]] ?? []
        func isSelected(_ stream: [String: Any]) -> Bool {
            stream["selected"] as? Bool == true || integer(stream["selected"]) == 1
        }
        if requiresNoServerSubtitles, streams.contains(where: { stream in
            let decision = stream["decision"] as? String
            // Plex can report the saved track as selected while explicitly ignoring it for this encoder.
            guard integer(stream["streamType"]) == 3, decision != "ignore" else { return false }
            return isSelected(stream) || ["burn", "copy", "transcode", "directplay", "directstream"].contains(decision ?? "")
        }) {
            throw PlaybackFailure(String(localized: "Plex delivered unexpected subtitles for this file."))
        }
        if requiresVideoTranscode {
            let video = streams.filter { integer($0["streamType"]) == 1 }
            guard video.count == 1, video.first?["decision"] as? String == "transcode" else {
                throw PlaybackFailure("Plex did not prepare video with the selected embedded caption.")
            }
        }
        if let audioID {
            let selectedAudio = streams.filter {
                integer($0["streamType"]) == 2 && isSelected($0)
            }
            guard selectedAudio.count == 1, integer(selectedAudio.first?["id"]) == audioID else {
                throw PlaybackFailure("Plex did not confirm the selected audio in the HLS encoder.")
            }
        }
        let burned = streams.filter { integer($0["streamType"]) == 3 && $0["decision"] as? String == "burn" }
        if let subtitleID {
            guard burned.count == 1, integer(burned.first?["id"]) == subtitleID else {
                throw PlaybackFailure("Plex did not render the selected subtitle track.")
            }
        } else if !burned.isEmpty {
            throw PlaybackFailure("Plex could not turn off the rendered subtitle.")
        }
    }

    func loadMarkers(itemID: String, runtime: Double?) async throws -> [PlaybackServer.Segment] {
        let path = try PlexCatalog.route(for: .detail(itemID)).path
        let data = try await send(PlexCatalog.Route(path: path, query: [URLQueryItem(name: "includeMarkers", value: "1")]))
        return try PlaybackProviderMarkers.plex(data, itemID: itemID, runtime: runtime)
    }

    @discardableResult
    func report(_ event: PlaybackServer.PlaybackEvent, playback: PlaybackRequest, stream: PlaybackServer.Stream,
                seconds: Double, paused: Bool, confirmsEncoderRelease: Bool = false) async -> Bool {
        let state = event == .stop ? "stopped" : (paused && event == .progress ? "paused" : "playing")
        let query = PlexCatalog.timeline(itemID: playback.itemID, state: state, seconds: seconds,
                                         runtime: stream.runtime, sessionID: stream.sessionID)
        let reported = (try? await send(PlexCatalog.Route(path: "/:/timeline", query: query))) != nil
        guard event == .stop else { return true }
        guard confirmsEncoderRelease else {
            await release(stream, isAudio: playback.isAudio)
            return reported
        }
        let session = stream.verifiedCappedSplitEpisode == nil ? stream.encoderSessionID ?? stream.sessionID : stream.encoderSessionID
        guard stream.method == "Transcode", stream.verifiedPlexNextUpBitrate != nil || stream.verifiedCappedSplitEpisode != nil,
              let session, UUID(uuidString: session) != nil,
              stream.verifiedCappedSplitEpisode == nil || session != stream.sessionID else {
            if stream.verifiedCappedSplitEpisode == nil { await release(stream, isAudio: playback.isAudio) }
            return false
        }
        let stopped = await stopEncoder(session, isAudio: false)
        guard reported, stopped else { return false }
        return await confirmsPlexEncoderEnded(session)
    }

    func release(_ stream: PlaybackServer.Stream, isAudio: Bool) async {
        guard stream.method == "Transcode", let id = stream.encoderSessionID ?? stream.sessionID else { return }
        await stopEncoder(id, isAudio: isAudio)
    }

    @discardableResult
    private func stopEncoder(_ id: String, isAudio: Bool) async -> Bool {
        do {
            _ = try await send(PlexCatalog.Route(path: Self.transcoder(isAudio: isAudio) + "/stop", query: [
                URLQueryItem(name: "session", value: id),
                URLQueryItem(name: "X-Plex-Session-Identifier", value: id)
            ]))
            return true
        } catch MediaServerError.http(404) {
            // Stock Plex can send 404 when the stopped timeline already ended this encoder.
            return true
        } catch {
            return false
        }
    }

    private func confirmsPlexEncoderEnded(_ session: String) async -> Bool {
        let path = Self.transcoder(isAudio: false) + "/session/\(session)/base/index.m3u8"
        guard let url = try? PlexCatalog.url(base: baseURL, path: path, query: identity, token: token) else { return false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        PlexLinkClient.configure(&request, deviceID: deviceID, token: token)
        switch await encoderPlaylistStatus(request) {
        case .absent:
            return true
        case .unverified:
            return false
        case .active:
            // Stock Plex can still serve the old playlist briefly after acknowledging Stop.
            do { try await Task.sleep(for: .milliseconds(150)) }
            catch { return false }
            return await encoderPlaylistStatus(request) == .absent
        }
    }

    private enum EncoderPlaylistStatus {
        case absent, active, unverified
    }

    private func encoderPlaylistStatus(_ request: URLRequest) async -> EncoderPlaylistStatus {
        guard !Task.isCancelled, let (body, response) = try? await MediaServer.stream(for: request, allowsRedirects: false) else {
            return .unverified
        }
        defer { body.task.cancel() }
        guard !Task.isCancelled, response.url == request.url else { return .unverified }
        if response.statusCode == 404 { return .absent }
        guard response.statusCode == 200 else { return .unverified }

        do {
            var bytes = body.makeAsyncIterator()
            for byte in "#EXTM3U".utf8 {
                guard try await bytes.next() == byte else { return .unverified }
            }
            let lineEnding = try await bytes.next()
            return lineEnding == 0x0A || lineEnding == 0x0D ? .active : .unverified
        } catch {
            return .unverified
        }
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

private actor PlexHLSTrackPreferenceGate {
    struct Key: Hashable {
        let server: URL
        let partID: Int
    }

    private var active: Set<Key> = []

    func claim(_ key: Key) -> Bool { active.insert(key).inserted }
    func release(_ key: Key) { active.remove(key) }
}
