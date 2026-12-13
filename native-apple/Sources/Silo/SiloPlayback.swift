import CoreGraphics
import Foundation

extension SiloTitle {
    func permitsScopedPlayback(verified: SiloTitle?, loadedProfile: SiloClient.ProfileIdentity?,
                               requiredProfile: SiloClient.ProfileIdentity) -> Bool {
        loadedProfile == requiredProfile && verified?.id == id && verified?.kind == kind
    }
}

extension SiloClient {
    func playbackVersions(_ item: SiloTitle, fresh: Bool = false, forProfile profile: ProfileIdentity) async throws -> [SiloFileVersion] {
        guard activeProfile == profile else { throw CancellationError() }
        if let listed = item.versions, !listed.isEmpty { return listed }
        let result: SiloItems<SiloFileVersion> = try await decoded(["catalog", "items", item.id, "versions"],
            query: [URLQueryItem(name: "image_size", value: "large")], fresh: fresh, forProfile: profile)
        return result.items
    }

    func canPickPlaybackTracks(forProfile profile: ProfileIdentity) async throws -> Bool {
        let capabilities = try await playbackCapabilities(forProfile: profile)
        return capabilities.canPinFile
    }

    private func playbackCapabilities(forProfile profile: ProfileIdentity) async throws -> SiloPlaybackCapabilities {
        let capabilities: SiloPlaybackCapabilities = try await decoded(["playback", "capabilities"], forProfile: profile)
        guard capabilities.allowed, capabilities.protocols.contains(3), !capabilities.installationID.isEmpty else {
            throw SiloClientError.playbackUnavailable
        }
        return capabilities
    }

    func supportsWatchTogetherPlayback(forProfile profile: ProfileIdentity) async throws -> Bool {
        let capabilities = try await playbackCapabilities(forProfile: profile)
        return capabilities.canPinFile && capabilities.canCoordinateRoomPlayback
    }

    func startPlayback(_ item: SiloTitle, startSeconds: Double, selectedFileID: String? = nil,
                       formFactor: String = "phone", forProfile expected: ProfileIdentity? = nil,
                       chromecast: Bool = false, trackSelection: PlaybackTrackSelection? = nil,
                       watchTogether: Bool = false) async throws -> SiloPlaybackSession {
        guard let profile = expected ?? activeProfile else { throw SiloClientError.profileRequired }
        guard activeProfile == profile else { throw CancellationError() }
        if chromecast || watchTogether {
            guard item.kind == .movie || item.kind == .episode, selectedFileID != nil else {
                throw SiloClientError.playbackUnavailable
            }
        }
        let versions = try await playbackVersions(item, fresh: watchTogether, forProfile: profile)
        guard let defaultVersion = versions.first else { throw SiloClientError.playbackUnavailable }
        let version: SiloFileVersion
        if let selectedFileID {
            let matches = versions.filter { $0.id == selectedFileID }
            guard matches.count == 1, let selected = matches.first else { throw SiloClientError.playbackUnavailable }
            version = selected
        } else {
            version = defaultVersion
        }
        if let trackSelection {
            guard !chromecast, [.movie, .episode].contains(item.kind),
                  versions.filter({ $0.id == version.id }).count == 1,
                  trackSelection.validated(for: version.id, audio: version.indexedAudioTracks?.map(\.index) ?? [],
                                           subtitles: version.indexedSubtitleTracks.map(\.index)) == trackSelection else {
                throw SiloClientError.playbackUnavailable
            }
        }
        let seriesID = SiloEpisodeIdentity(item.id).flatMap { $0.matches(item) ? $0.seriesID : nil }
        let creditTitleID = item.kind == .movie || item.kind == .episode ? item.id : nil
        let source = SiloPlaybackSource(fileID: version.id, catalogTitleID: item.id, seriesID: seriesID,
                                        creditTitleID: creditTitleID, versions: versions,
                                        selectedEdition: version.id != defaultVersion.id)
        return try await beginPlayback(source, startSeconds: startSeconds, formFactor: formFactor, forProfile: profile,
                                       chromecast: chromecast, tracks: trackSelection,
                                       subtitles: version.indexedSubtitleTracks, watchTogether: watchTogether)
    }

    func startExtraPlayback(_ extraID: String, parent: SiloTitle, forProfile profile: ProfileIdentity,
                            formFactor: String = "phone") async throws -> SiloPlaybackSession {
        guard activeProfile == profile else { throw CancellationError() }
        guard let extra = parent.localExtras.first(where: { $0.id == extraID }) else { throw SiloClientError.playbackUnavailable }
        let source = SiloPlaybackSource(fileID: extra.fileID, catalogTitleID: nil, seriesID: nil, creditTitleID: nil,
                                        versions: [], selectedEdition: false)
        return try await beginPlayback(source, startSeconds: 0, formFactor: formFactor, forProfile: profile)
    }

    private func beginPlayback(_ source: SiloPlaybackSource, startSeconds: Double, formFactor: String,
                               forProfile profile: ProfileIdentity, chromecast: Bool = false,
                               tracks: PlaybackTrackSelection? = nil, subtitles: [SiloPreplaySubtitle] = [],
                               watchTogether: Bool = false) async throws -> SiloPlaybackSession {
        let capabilities = try await playbackCapabilities(forProfile: profile)
        guard tracks == nil || capabilities.canPinFile else { throw SiloClientError.playbackUnavailable }
        if watchTogether, !(capabilities.canPinFile && capabilities.canCoordinateRoomPlayback) {
            throw SiloClientError.playbackUnavailable
        }
        let roomReanchor = watchTogether && capabilities.canReanchorSeek
        #if os(iOS)
        let ordinaryReanchor = !watchTogether && !chromecast && source.catalogTitleID != nil && capabilities.canReanchorSeek
        #else
        let ordinaryReanchor = false
        #endif
        let pinsEdition = (source.selectedEdition || chromecast || tracks != nil || watchTogether) && capabilities.canPinFile
        let fixedFileID = pinsEdition || chromecast || source.catalogTitleID == nil ? source.fileID : nil
        let body = try SiloPlaybackRequest.body(installationID: capabilities.installationID, fileID: source.fileID,
                                                profileID: profile.id, start: startSeconds, formFactor: formFactor,
                                                fixedFile: pinsEdition, chromecast: chromecast, tracks: tracks,
                                                roomReanchor: roomReanchor || ordinaryReanchor)
        let roomAuthority = watchTogether ? try await roomPlaybackAuthority(body: body, forProfile: profile) : nil
        let response: SiloPlaybackDecision
        if let roomAuthority {
            guard activeProfile == profile, !Task.isCancelled else { throw CancellationError() }
            let data = try await roomAuthority.open()
            do {
                response = try JSONDecoder().decode(SiloPlaybackDecision.self, from: data)
            } catch {
                let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let plan = record?["playback_plan"] as? [String: Any]
                if let id = (record?["session_id"] ?? plan?["session_id"]) as? String, !id.isEmpty {
                    await Self.releaseRoomCandidate(id, installationID: capabilities.installationID, authority: roomAuthority)
                }
                throw SiloClientError.invalidResponse
            }
        } else {
            response = try await decoded(["playback", "start"], method: "POST", body: body, forProfile: profile)
            guard response.outcome == "playable", response.plan != nil else { throw SiloClientError.playbackUnavailable }
        }
        guard let id = response.id ?? response.plan?.id, !id.isEmpty else { throw SiloClientError.playbackUnavailable }

        do {
            if watchTogether, activeProfile != profile || Task.isCancelled { throw CancellationError() }
            guard response.outcome == "playable", let plan = response.plan else { throw SiloClientError.playbackUnavailable }
            if chromecast || watchTogether, plan.effectiveFileID != source.fileID { throw SiloClientError.playbackUnavailable }
            if let fixedFileID, let effective = plan.effectiveFileID, effective != fixedFileID {
                throw SiloClientError.playbackUnavailable
            }
            let media = try playerPlan(plan, sessionID: id, fallbackFileID: source.fileID, forProfile: profile,
                                       chromecast: chromecast, roomReanchor: roomReanchor, ordinaryReanchor: ordinaryReanchor)
            if let tracks {
                try verifyPreplayTracks(tracks, fileID: source.fileID, subtitles: subtitles, decision: plan, media: media)
            }
            return SiloPlaybackSession(client: self, plan: media, decision: plan, start: body, sessionID: id,
                                       installationID: capabilities.installationID, profile: profile,
                                       titleID: source.catalogTitleID, seriesID: source.seriesID, creditTitleID: source.creditTitleID,
                                       versions: source.versions,
                                       fixedFileID: fixedFileID, ordinaryReanchorEnabled: ordinaryReanchor,
                                       releaseRoomLease: roomAuthority?.release)
        } catch {
            if let roomAuthority {
                await Self.releaseRoomCandidate(id, installationID: capabilities.installationID, authority: roomAuthority)
            } else if let body = try? JSONSerialization.data(withJSONObject: [
                "installation_id": capabilities.installationID, "stop_id": UUID().uuidString.lowercased(),
            ]) {
                _ = try? await send(["playback", id], method: "DELETE", body: body, forProfile: profile)
            }
            throw error
        }
    }

    private static func releaseRoomCandidate(_ id: String, installationID: String, authority: RoomPlaybackAuthority) async {
        guard let body = try? JSONSerialization.data(withJSONObject: [
            "installation_id": installationID, "stop_id": UUID().uuidString.lowercased(),
        ]) else { return }
        let release = Task { try? await authority.release(id, body) }
        await release.value
    }

    private func verifyPreplayTracks(_ selection: PlaybackTrackSelection, fileID: String, subtitles: [SiloPreplaySubtitle],
                                     decision: SiloPlaybackDecision.Plan, media: SiloPlaybackPlan) throws {
        // Original HTTP can leave the selection up to AVPlayer. The authorized HLS plan must name the choice.
        guard decision.effectiveFileID == fileID, media.isHLS else { throw SiloClientError.incompatibleStream }
        if let audio = selection.audioIndex, media.selectedAudioID != "file:\(fileID):audio:\(audio)" {
            throw SiloClientError.incompatibleStream
        }
        switch selection.subtitles {
        case .automatic: break
        case .off:
            let mode = decision.subtitles?.mode
            guard decision.selectedTracks?.subtitle == nil, decision.subtitles?.trackID == nil,
                  mode == nil || mode == "off" || mode == "none" else { throw SiloClientError.incompatibleStream }
        case .track(let index):
            let identifier = "file:\(fileID):subtitle:\(index)"
            let track = decision.selectedTracks?.subtitle
            let expected = subtitles.first { $0.index == index }
            let choices = decision.subtitles?.inventory?.filter { $0.trackID == identifier && $0.index == index }
            guard let expected, let choices, choices.count == 1, let delivered = choices.first,
                  delivered.source == expected.source, track?.id == identifier, track?.index == nil || track?.index == index,
                  decision.subtitles?.trackID == identifier,
                  media.selectedSubtitleID == identifier || media.embeddedSubtitles.sidecar?.id == identifier
                    || media.embeddedSubtitles.burnedSubtitleID == identifier else { throw SiloClientError.incompatibleStream }
            if expected.source == "embedded", let containerIndex = expected.containerIndex,
               let url = delivered.url, let query = URLComponents(string: url)?.queryItems {
                let reported = query.filter { $0.name == "embedded_stream_index" }.map(\.value)
                guard reported.isEmpty || reported == [String(containerIndex)] else { throw SiloClientError.incompatibleStream }
            }
        }
    }

    fileprivate func playerPlan(_ plan: SiloPlaybackDecision.Plan, sessionID: String, fallbackFileID: String,
                                forProfile profile: ProfileIdentity, chromecast: Bool = false,
                                roomReanchor: Bool = false, ordinaryReanchor: Bool = false) throws -> SiloPlaybackPlan {
        guard plan.stream.headers?.isEmpty != false, chromecast ? plan.chromecastContentType != nil : plan.isCompatible else {
            throw SiloClientError.incompatibleStream
        }
        let url = try streamURL(plan.stream.url, forProfile: profile)
        if chromecast { try verifyChromecastStream(url, sessionID: sessionID, isHLS: plan.delivery != "original_http") }
        let fileID = plan.effectiveFileID ?? fallbackFileID
        let subtitles = plan.subtitles?.mode == "burn_in" ? [] :
            plan.subtitles?.tracks(client: self, sessionID: sessionID, fileID: fileID) ?? []
        let selected = plan.subtitles?.mode == "render" ? plan.subtitles?.trackID : nil
        let isHLS = ["server_remux_hls", "server_transcode_hls"].contains(plan.delivery)
        let canReplan = plan.planID?.isEmpty == false && plan.attemptKey?.isEmpty == false
        let embedded: SiloEmbeddedSubtitles = isHLS
            ? plan.subtitles?.embeddedSubtitles(client: self, sessionID: sessionID, fileID: fileID,
                transcoded: plan.delivery == "server_transcode_hls", reportedID: plan.selectedTracks?.subtitle?.id,
                reportedIndex: plan.selectedTracks?.subtitle?.index) ?? .empty : .empty
        let sourceDuration = (plan.source?.duration).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let advertisedWindow = canReplan && isHLS && plan.timeline?.canSeekAnywhere == false
            && SiloPlaybackPlan.hlsTransportMarker(in: url) != nil
        let roomReanchorDuration = roomReanchor && advertisedWindow ? sourceDuration : nil
        let ordinaryReanchorDuration = ordinaryReanchor && advertisedWindow ? sourceDuration : nil
        return SiloPlaybackPlan(url: url, fileID: fileID, startSeconds: plan.timeline?.start ?? 0,
                                timelineOffset: plan.timeline?.offset ?? 0,
                                canChangeQuality: canReplan, isHLS: isHLS, supportsServerAudioSelection: isHLS && canReplan,
                                selectedAudioID: plan.selectedAudioID(for: fileID), subtitles: subtitles, selectedSubtitleID: subtitles.first { $0.id == selected }?.id,
                                embeddedSubtitles: embedded, sourceDuration: sourceDuration, roomReanchorDuration: roomReanchorDuration,
                                ordinaryReanchorDuration: ordinaryReanchorDuration)
    }

    private func verifyChromecastStream(_ url: URL, sessionID: String, isHLS: Bool) throws {
        guard PlaybackHTTP.sameOrigin(url, baseURL), url.user == nil, url.password == nil,
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              query.filter({ $0.name == "token" && $0.value?.isEmpty == false }).count == 1,
              query.filter({ $0.name == "token" }).count == 1 else { throw SiloClientError.incompatibleStream }
        let path = url.path.split(separator: "/").map(String.init)
        let base = baseURL.path.split(separator: "/").map(String.init) + ["api", "v2"]
        let validPath = isHLS
            ? path.starts(with: base + ["playback", "transcode", sessionID]) && url.pathExtension.lowercased() == "m3u8"
            : path == base + ["stream", sessionID]
        guard validPath else { throw SiloClientError.incompatibleStream }
    }
}

private struct SiloPlaybackSource {
    let fileID: String
    let catalogTitleID: String?
    let seriesID: String?
    let creditTitleID: String?
    let versions: [SiloFileVersion]
    let selectedEdition: Bool
}

enum SiloPlaybackQuality: Int, CaseIterable, Identifiable, Sendable {
    case automatic = 0
    case mbps16 = 16_000
    case mbps8 = 8_000
    case mbps4 = 4_000
    case mbps2 = 2_000

    var id: Int { rawValue }
    var title: String { self == .automatic ? "Automatic" : "\(rawValue / 1_000) Mbps" }
    var ceiling: Int? { self == .automatic ? nil : rawValue }
}

struct SiloPlaybackPlan: Sendable {
    let url: URL
    let fileID: String
    let startSeconds: Double
    let timelineOffset: Double
    let canChangeQuality: Bool
    let isHLS: Bool
    let supportsServerAudioSelection: Bool
    let selectedAudioID: String?
    let subtitles: [SiloSubtitleTrack]
    let selectedSubtitleID: String?
    let embeddedSubtitles: SiloEmbeddedSubtitles
    let sourceDuration: Double?
    let roomReanchorDuration: Double?
    var ordinaryReanchorDuration: Double? = nil
    let subtitleRevision = UUID()

    fileprivate static func hlsTransportMarker(in url: URL) -> String? {
        let tokens = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "silo_transport" }
        guard tokens?.count == 1, let marker = tokens?.first?.value, !marker.isEmpty else { return nil }
        return marker
    }

    func sourcePosition(_ playerSeconds: Double) -> Double {
        max(0, ((playerSeconds + timelineOffset) * 1_000).rounded() / 1_000)
    }

    func subtitleText(_ cues: PlaybackSubtitleCues, playerSeconds: Double, delayMilliseconds: Int) -> String? {
        guard let position = subtitleSourcePosition(playerSeconds) else { return nil }
        let delay = embeddedSubtitles.burnedSubtitleID == nil ? Double(delayMilliseconds) / 1_000 : 0
        return cues.text(at: position - delay)
    }

    func subtitlePreview(_ cues: PlaybackSubtitleCues, playerSeconds: Double,
                         delayMilliseconds: Int) -> PrimarySubtitleCuePreview? {
        guard embeddedSubtitles.burnedSubtitleID == nil, let position = subtitleSourcePosition(playerSeconds) else {
            return nil
        }
        return cues.preview(at: position, delayMilliseconds: delayMilliseconds)
    }

    private func subtitleSourcePosition(_ playerSeconds: Double) -> Double? {
        guard playerSeconds.isFinite, timelineOffset.isFinite else { return nil }
        let position = sourcePosition(playerSeconds)
        return position.isFinite ? position : nil
    }

    func videoTimeline(playerSeconds: Double, playerDuration: Double, seekableRanges: [ClosedRange<Double>],
                       rate: Double) -> VideoPlaybackTimelineSample? {
        guard playerSeconds.isFinite, playerDuration.isFinite, playerDuration > 0, timelineOffset.isFinite else { return nil }
        let fullRange = 0...playerDuration
        let playerRange: ClosedRange<Double>
        if isHLS {
            // HLS playback may expose disjoint ranges. Keep seeking within the current window.
            guard let available = seekableRanges.first(where: { $0.contains(playerSeconds) }) else { return nil }
            let start = max(fullRange.lowerBound, available.lowerBound)
            let end = min(fullRange.upperBound, available.upperBound)
            guard start < end else { return nil }
            playerRange = start...end
        } else {
            playerRange = fullRange
        }
        let duration = sourcePosition(playerDuration)
        let start = sourcePosition(playerRange.lowerBound)
        let end = sourcePosition(playerRange.upperBound)
        guard duration.isFinite, end > start else { return nil }
        return VideoPlaybackTimelineSample(position: min(duration, sourcePosition(playerSeconds)), duration: duration,
                                           seekRange: start...end, rate: rate)
    }

    func videoTimelineSeek(_ sourceSeconds: Double, in timeline: VideoPlaybackTimelineSample) -> Double? {
        guard sourceSeconds.isFinite, timeline.seekRange.contains(sourceSeconds) else { return nil }
        return max(0, sourceSeconds - timelineOffset)
    }
}

actor SiloPlaybackSession {
    nonisolated let plan: SiloPlaybackPlan
    private let client: SiloClient
    private let sessionID: String
    private let installationID: String
    private let profile: SiloClient.ProfileIdentity
    private let titleID: String?
    private let seriesID: String?
    private let creditTitleID: String?
    private let fixedFileID: String?
    private let ordinaryReanchorEnabled: Bool
    private let releaseRoomLease: (@Sendable (String, Data) async throws -> Void)?
    private let start: Data
    private var audioByFileID: [String: [SiloAudioTrack]]
    private var chaptersByFileID: [String: [PlaybackChapter]]
    private var storyboardByFileID: [String: SiloStoryboard] = [:]
    private var unavailableStoryboards: [String: Date] = [:]
    private var spriteSheet: (url: URL, image: CGImage)?
    private var markersByFileID: [String: SiloMarkerResponse] = [:]
    private var currentPlan: SiloPlaybackPlan
    private var decision: SiloPlaybackDecision.Plan
    private var planAttemptID = UUID().uuidString.lowercased()
    private var isReplanning = false
    private var credentialRenewalAttempt: UUID?
    private var bandwidthCap: Int?
    private var lastSeriesSubtitlePreference: SiloSeriesSubtitlePreference?
    private var downloadingRemoteSubtitle = false
    private var sequence = 0
    private var stopping: Task<Void, Error>?
    private var stopRequiredConfirmation = false
    private var terminalCreditPlan: UUID?
    private var didAttemptCreditWatched = false

    func automationScope() async -> String? {
        await client.playbackAutomationScope(for: profile)
    }

    func roomAttachmentID(forProfile expected: SiloClient.ProfileIdentity) async throws -> String {
        guard releaseRoomLease != nil, profile == expected, stopping == nil,
              await client.activeProfile == expected, !Task.isCancelled else { throw CancellationError() }
        return sessionID
    }

    func receiverProfile() -> SiloClient.ProfileIdentity { profile }

    func authorizesReceiverPlayback() async -> Bool {
        await client.activeProfile == profile && stopping == nil
    }

    func receiverContentType() -> String? { decision.chromecastContentType }

    fileprivate init(client: SiloClient, plan: SiloPlaybackPlan, decision: SiloPlaybackDecision.Plan, start: Data,
                     sessionID: String, installationID: String, profile: SiloClient.ProfileIdentity,
                     titleID: String?, seriesID: String?, creditTitleID: String?,
                     versions: [SiloFileVersion], fixedFileID: String?, ordinaryReanchorEnabled: Bool,
                     releaseRoomLease: (@Sendable (String, Data) async throws -> Void)? = nil) {
        self.client = client
        self.plan = plan
        currentPlan = plan
        self.decision = decision
        self.start = start
        self.sessionID = sessionID
        self.installationID = installationID
        self.profile = profile
        self.titleID = titleID
        self.seriesID = seriesID
        self.creditTitleID = creditTitleID
        self.fixedFileID = fixedFileID
        self.ordinaryReanchorEnabled = ordinaryReanchorEnabled
        self.releaseRoomLease = releaseRoomLease
        audioByFileID = versions.reduce(into: [:]) { choices, version in
            choices[version.id] = choices[version.id] ?? version.indexedAudioTracks
        }
        chaptersByFileID = Dictionary(grouping: versions, by: \.id).compactMapValues { versions in
            guard versions.count == 1 else { return nil }
            return versions.first?.playbackChapters
        }
    }

    func audioTracks(for plan: SiloPlaybackPlan) async throws -> [SiloAudioTrack] {
        try checkPlan(plan)
        guard plan.supportsServerAudioSelection else { return [] }
        guard await client.activeProfile == profile else { throw CancellationError() }
        try checkPlan(plan)
        if let cached = audioByFileID[plan.fileID] { return cached }
        guard let titleID else { return [] }
        let versions: SiloItems<SiloFileVersion> = try await client.decoded(["catalog", "items", titleID, "versions"],
            query: [URLQueryItem(name: "image_size", value: "large"), URLQueryItem(name: "file_id", value: plan.fileID)],
            forProfile: profile)
        try checkPlan(plan)
        let matches = versions.items.filter { $0.id == plan.fileID }
        let tracks = matches.count == 1 ? matches.first?.indexedAudioTracks ?? [] : []
        audioByFileID[plan.fileID] = tracks
        return tracks
    }

    func chapters(for plan: SiloPlaybackPlan) async throws -> [PlaybackChapter] {
        try checkPlan(plan)
        guard let titleID, await client.activeProfile == profile else { throw CancellationError() }
        try checkPlan(plan)
        if let cached = chaptersByFileID[plan.fileID] { return cached }

        let query = [URLQueryItem(name: "image_size", value: "large"), URLQueryItem(name: "file_id", value: plan.fileID)]
        let path = ["catalog", "items", titleID]
        let detail: SiloTitle = try await client.decoded(path, query: query, forProfile: profile)
        try checkPlan(plan)
        guard detail.id == titleID, detail.kind == .movie || detail.kind == .episode else { return [] }
        let versions: [SiloFileVersion]
        if let listed = detail.versions {
            versions = listed
        } else {
            let response: SiloItems<SiloFileVersion> = try await client.decoded(path + ["versions"], query: query, forProfile: profile)
            versions = response.items
        }
        guard await client.activeProfile == profile else { throw CancellationError() }
        try checkPlan(plan)
        let matching = versions.filter { $0.id == plan.fileID }
        let chapters = matching.count == 1 ? matching.first?.playbackChapters ?? [] : []
        chaptersByFileID[plan.fileID] = chapters
        return chapters
    }

    func storyboardThumbnail(at sourceSeconds: Double, for plan: SiloPlaybackPlan) async throws -> CGImage? {
        guard let storyboard = try await storyboardManifest(for: plan),
              let tile = storyboard.tile(at: sourceSeconds, now: .now) else { return nil }
        let image = try await storyboardSheet(for: tile, plan: plan)
        guard tile.expiresAt > .now else { return nil }
        return image.cropping(to: tile.rect)
    }

    func storyboardFilmstrip(at sourceSeconds: [Double], for plan: SiloPlaybackPlan) async throws -> [Double: CGImage] {
        guard !sourceSeconds.isEmpty, sourceSeconds.count <= VideoTimelineStoryboardGeometry.maxStripNeighborsPerSide * 2,
              let storyboard = try await storyboardManifest(for: plan) else { return [:] }
        let requests = Set(sourceSeconds.filter(\.isFinite)).compactMap { position in
            storyboard.tile(at: position, now: .now).map { (position: position, tile: $0) }
        }
        var groups = Dictionary(grouping: requests) { $0.tile.sheetURL }
        let cachedGroup = spriteSheet.flatMap { groups.removeValue(forKey: $0.url) }
        let batches = (cachedGroup.map { [$0] } ?? []) + Array(groups.values)
        var previews: [Double: (image: CGImage, expiresAt: Date)] = [:]
        for batch in batches {
            guard let first = batch.first else { continue }
            do {
                try await requireStoryboardScope(plan)
                let sheet = try await storyboardSheet(for: first.tile, plan: plan)
                for request in batch where request.tile.expiresAt > .now {
                    guard let crop = sheet.cropping(to: request.tile.rect),
                          let frame = SiloStoryboardImages.filmstripPreview(crop) else { continue }
                    previews[request.position] = (frame, request.tile.expiresAt)
                }
            } catch {
                try await requireStoryboardScope(plan)
            }
        }
        try await requireStoryboardScope(plan)
        return previews.compactMapValues { $0.expiresAt > .now ? $0.image : nil }
    }

    private func storyboardManifest(for plan: SiloPlaybackPlan) async throws -> SiloStoryboard? {
        try await requireStoryboardScope(plan)
        guard let titleID else { return nil }
        if let unavailable = unavailableStoryboards[plan.fileID], unavailable > .now { return nil }
        let storyboard: SiloStoryboard
        if let saved = storyboardByFileID[plan.fileID], !saved.needsRefresh(at: .now) {
            storyboard = saved
        } else {
            let data: Data
            do {
                data = try await client.send(["watch", titleID, "trickplay"],
                                             query: [URLQueryItem(name: "file_id", value: plan.fileID)],
                                             fresh: true, forProfile: profile)
            } catch SiloClientError.http(404) {
                try await requireStoryboardScope(plan)
                unavailableStoryboards[plan.fileID] = .now.addingTimeInterval(600)
                return nil
            }
            try await requireStoryboardScope(plan)
            storyboard = try SiloStoryboard(data: data, fileID: plan.fileID, server: client.baseURL, now: .now)
            storyboardByFileID[plan.fileID] = storyboard
        }
        return storyboard
    }

    private func storyboardSheet(for tile: SiloStoryboard.Tile, plan: SiloPlaybackPlan) async throws -> CGImage {
        if let spriteSheet, spriteSheet.url == tile.sheetURL { return spriteSheet.image }
        let image = try await SiloStoryboardImages.load(tile) { [weak self] in
            guard let self else { return false }
            do {
                try await self.requireStoryboardScope(plan)
                return true
            } catch { return false }
        }
        try await requireStoryboardScope(plan)
        spriteSheet = (tile.sheetURL, image)
        return image
    }

    private func requireStoryboardScope(_ plan: SiloPlaybackPlan) async throws {
        try checkPlan(plan)
        guard await client.activeProfile == profile else { throw CancellationError() }
        try checkPlan(plan)
    }

    func changeAudio(_ track: SiloAudioTrack, for plan: SiloPlaybackPlan,
                     playerSeconds: Double) async throws -> SiloPlaybackPlan {
        try checkPlan(plan)
        guard plan.supportsServerAudioSelection, audioByFileID[plan.fileID]?.contains(track) == true else {
            throw CancellationError()
        }
        if plan.selectedAudioID == track.id { return currentPlan }
        let audio = SiloPlaybackDecision.Tracks.Identity(id: track.id, index: track.index)
        let tracks = SiloPlaybackDecision.Tracks(audio: audio, subtitle: decision.selectedTracks?.subtitle)
        return try await replan(.trackChange, playerSeconds: playerSeconds, ceiling: bandwidthCap,
                                requiredFileID: plan.fileID, selectedTracks: tracks)
    }

    func loadMarkers(for plan: SiloPlaybackPlan) async throws -> SiloMarkerResponse {
        try checkPlan(plan)
        guard titleID != nil else { return .empty }
        guard await client.activeProfile == profile else { throw CancellationError() }
        try checkPlan(plan)
        if let cached = markersByFileID[plan.fileID] { return cached }

        let markers: SiloMarkerResponse
        do {
            markers = try await client.decoded(["markers", "files", plan.fileID], forProfile: profile)
        } catch SiloClientError.http(404) {
            markers = .empty
        }
        try checkPlan(plan)
        guard markers.fileID == nil || markers.fileID == plan.fileID else { throw SiloClientError.invalidResponse }
        markersByFileID[plan.fileID] = markers
        return markers
    }

    func loadSubtitle(_ track: SiloSubtitleTrack, for plan: SiloPlaybackPlan) async throws -> PlaybackSubtitleCues {
        guard stopping == nil, !isReplanning, currentPlan.subtitleRevision == plan.subtitleRevision,
              currentPlan.subtitles.contains(track) || currentPlan.embeddedSubtitles.sidecar == track else {
            throw CancellationError()
        }
        // Silo may read the entire media file when it first extracts an embedded text track.
        let extractionTimeout: TimeInterval? = currentPlan.embeddedSubtitles.sidecar == track ? 180 : nil
        let data = try await client.subtitleData(track, forProfile: profile, timeout: extractionTimeout)
        guard stopping == nil, currentPlan.subtitleRevision == plan.subtitleRevision else { throw CancellationError() }
        return try PlaybackSubtitleCues.sidecar(data, format: track.format, offset: 0)
    }

    func searchRemoteSubtitles(language: String, for plan: SiloPlaybackPlan) async throws -> [SiloRemoteSubtitleChoice] {
        try checkPlan(plan)
        let results = try await client.searchRemoteSubtitles(language: language, fileID: plan.fileID, forProfile: profile)
        try checkPlan(plan)
        var seen = Set<SiloRemoteSubtitleChoice.ID>()
        return results.map { SiloRemoteSubtitleChoice(result: $0, planRevision: plan.subtitleRevision) }
            .filter { seen.insert($0.id).inserted }
    }

    func downloadRemoteSubtitle(_ choice: SiloRemoteSubtitleChoice, for plan: SiloPlaybackPlan,
                                delays: [Duration] = RemoteSubtitleDownloadClient.appearanceDelays) async throws -> SiloRemoteSubtitleReceipt? {
        try checkPlan(plan)
        guard !downloadingRemoteSubtitle, choice.planRevision == plan.subtitleRevision else { throw CancellationError() }
        downloadingRemoteSubtitle = true
        defer { downloadingRemoteSubtitle = false }
        let id = try await client.downloadRemoteSubtitle(choice.result, fileID: plan.fileID, delays: delays,
                                                         forProfile: profile) { try await self.checkPlan(plan) }
        try checkPlan(plan)
        return id.map { SiloRemoteSubtitleReceipt(id: $0, planRevision: plan.subtitleRevision) }
    }

    func refreshRemoteSubtitle(_ saved: SiloRemoteSubtitleReceipt, for plan: SiloPlaybackPlan,
                               playerSeconds: Double) async throws -> SiloRemoteSubtitleActivation {
        try checkPlan(plan)
        guard saved.planRevision == plan.subtitleRevision else { throw CancellationError() }
        let tracks = plan.embeddedSubtitles.selected == nil ? nil
            : SiloPlaybackDecision.Tracks(audio: decision.selectedTracks?.audio, subtitle: nil)
        let updated = try await replan(.trackChange, playerSeconds: playerSeconds, ceiling: bandwidthCap,
                                       requiredFileID: plan.fileID, selectedTracks: tracks)
        let matches = updated.embeddedSubtitles.selected == nil
            ? updated.subtitles.filter { $0.storedID == saved.id } : []
        return SiloRemoteSubtitleActivation(plan: updated, track: matches.count == 1 ? matches.first : nil)
    }

    func changeEmbeddedSubtitle(_ choice: SiloEmbeddedSubtitleTrack?, for plan: SiloPlaybackPlan,
                                playerSeconds: Double) async throws -> SiloPlaybackPlan {
        try checkPlan(plan)
        if let choice {
            guard currentPlan.embeddedSubtitles.choices.contains(choice) else { throw CancellationError() }
        } else if currentPlan.embeddedSubtitles.selected == nil {
            return currentPlan
        }
        let subtitle = choice.map { SiloPlaybackDecision.Tracks.Identity(id: $0.id, index: $0.index) }
        let tracks = SiloPlaybackDecision.Tracks(audio: decision.selectedTracks?.audio, subtitle: subtitle)
        return try await replan(.trackChange, playerSeconds: playerSeconds, ceiling: bandwidthCap,
                                requiredFileID: plan.fileID, selectedTracks: tracks)
    }

    func rememberSeriesAudio(_ track: SiloAudioTrack, for plan: SiloPlaybackPlan) async {
        guard let seriesID, let preference = track.seriesPreference, (try? checkPlan(plan)) != nil,
              plan.supportsServerAudioSelection, currentPlan.selectedAudioID == track.id,
              audioByFileID[currentPlan.fileID]?.contains(track) == true else { return }
        await client.persistSeriesAudioPreference(preference, seriesID: seriesID, forProfile: profile) {
            await self.canRememberSeriesTrack(for: plan)
        }
    }

    func rememberSeriesSubtitle(_ intent: SiloSeriesSubtitleIntent, for plan: SiloPlaybackPlan) async {
        guard let seriesID else { return }
        do { try checkPlan(plan) } catch { return }

        let preference: SiloSeriesSubtitlePreference?
        switch intent {
        case .off:
            preference = currentPlan.embeddedSubtitles.selected == nil ? .off : nil
        case .track(let id):
            guard currentPlan.subtitles.contains(where: { $0.id == id }) ||
                  currentPlan.embeddedSubtitles.selected?.id == id else { return }
            preference = decision.subtitles?.seriesPreference(trackID: id, fileID: currentPlan.fileID)
        }
        guard let preference, preference != lastSeriesSubtitlePreference else { return }
        lastSeriesSubtitlePreference = preference

        await client.persistSeriesSubtitlePreference(preference, seriesID: seriesID, forProfile: profile) {
            await self.canRememberSeriesTrack(for: plan)
        }
    }

    private func canRememberSeriesTrack(for plan: SiloPlaybackPlan) -> Bool {
        (try? checkPlan(plan)) != nil
    }

    private func checkPlan(_ plan: SiloPlaybackPlan) throws {
        try Task.checkCancellation()
        guard stopping == nil, !isReplanning, currentPlan.subtitleRevision == plan.subtitleRevision else {
            throw CancellationError()
        }
    }

    func requiresHLSAuthorizationRenewal(for plan: SiloPlaybackPlan) async throws -> Bool {
        try checkPlan(plan)
        guard plan.isHLS, plan.canChangeQuality, credentialRenewalAttempt != plan.subtitleRevision else { return false }
        // Only a URL that Moonfin authorized using its account token changes here. Signed URLs remain intact.
        let renewedURL = try await client.streamURL(decision.stream.url, forProfile: profile)
        try checkPlan(plan)
        return renewedURL != plan.url && credentialRenewalAttempt != plan.subtitleRevision
    }

    func renewHLSAuthorization(for plan: SiloPlaybackPlan, playerSeconds: Double) async throws -> SiloPlaybackPlan? {
        guard try await requiresHLSAuthorizationRenewal(for: plan) else { return nil }
        try checkPlan(plan)
        guard credentialRenewalAttempt != plan.subtitleRevision else { return nil }
        credentialRenewalAttempt = plan.subtitleRevision
        return try await replan(.trackChange, playerSeconds: playerSeconds, ceiling: bandwidthCap, requiredFileID: plan.fileID)
    }

    func changeQuality(_ quality: SiloPlaybackQuality, playerSeconds: Double) async throws -> SiloPlaybackPlan {
        let updated = try await replan(.qualityChange, playerSeconds: playerSeconds, ceiling: quality.ceiling)
        bandwidthCap = quality.ceiling
        return updated
    }

    func isCurrentRoomPlan(_ displayed: SiloPlaybackPlan) -> Bool {
        currentPlan.subtitleRevision == displayed.subtitleRevision
    }

    func reanchorRoomPlayback(to sourcePosition: Double, forProfile expected: SiloClient.ProfileIdentity) async throws -> SiloPlaybackPlan {
        guard releaseRoomLease != nil, profile == expected, let duration = currentPlan.roomReanchorDuration,
              sourcePosition.isFinite, sourcePosition >= 0, sourcePosition < duration else {
            throw SiloClientError.incompatibleStream
        }
        return try await replan(.seekReanchor, playerSeconds: currentPlan.startSeconds, ceiling: bandwidthCap,
                               exactSourcePosition: sourcePosition)
    }

    func reanchorLocalPlayback(to sourcePosition: Double, for displayed: SiloPlaybackPlan,
                               validate: @escaping @Sendable (SiloPlaybackPlan) async throws -> Void) async throws -> SiloPlaybackPlan {
        try checkPlan(displayed)
        guard await client.activeProfile == profile else { throw CancellationError() }
        try checkPlan(displayed)
        guard releaseRoomLease == nil, let duration = currentPlan.ordinaryReanchorDuration,
              sourcePosition.isFinite, sourcePosition >= 0, sourcePosition < duration else {
            throw SiloClientError.incompatibleStream
        }
        return try await replan(.seekReanchor, playerSeconds: currentPlan.startSeconds, ceiling: bandwidthCap,
                                requiredFileID: currentPlan.fileID, exactSourcePosition: sourcePosition,
                                validateLocalSeek: validate)
    }

    private func replan(_ operation: SiloPlaybackRequest.Operation, playerSeconds: Double,
                        ceiling: Int?, requiredFileID: String? = nil,
                        selectedTracks: SiloPlaybackDecision.Tracks? = nil,
                        exactSourcePosition: Double? = nil,
                        validateLocalSeek: (@Sendable (SiloPlaybackPlan) async throws -> Void)? = nil) async throws -> SiloPlaybackPlan {
        guard currentPlan.canChangeQuality, let id = decision.planID, let key = decision.attemptKey else {
            throw SiloClientError.qualityChangeUnavailable
        }
        guard stopping == nil, !isReplanning else { throw CancellationError() }
        isReplanning = true
        defer { isReplanning = false }
        let position = exactSourcePosition ?? currentPlan.sourcePosition(playerSeconds.isFinite ? playerSeconds : currentPlan.startSeconds)
        let body = try SiloPlaybackRequest.replan(start: start, operation: operation, planID: id, attemptKey: key,
            planAttemptID: planAttemptID, position: position, selectedTracks: selectedTracks ?? decision.selectedTracks, ceiling: ceiling)
        let result: SiloPlaybackDecision
        do {
            result = try await client.decoded(["playback", sessionID, "replan"], method: "POST", body: body, forProfile: profile)
        } catch {
            let canRetry: Bool
            switch error {
            case SiloClientError.http(let status): canRetry = [408, 429].contains(status) || (500...599).contains(status)
            case let network as URLError: canRetry = [.timedOut, .networkConnectionLost].contains(network.code)
            default: canRetry = false
            }
            guard canRetry, stopping == nil else { throw error }
            result = try await client.decoded(["playback", sessionID, "replan"], method: "POST", body: body, forProfile: profile)
        }
        guard stopping == nil else { throw CancellationError() }
        guard result.id == nil || result.id == sessionID, result.outcome == "playable",
              let next = result.plan, next.id == nil || next.id == sessionID else {
            throw SiloClientError.playbackUnavailable
        }
        if operation == .seekReanchor {
            let expected = validateLocalSeek == nil ? fixedFileID : requiredFileID
            guard let expected, next.effectiveFileID?.utf8.elementsEqual(expected.utf8) == true,
                  result.id == sessionID || next.id == sessionID else { throw SiloClientError.invalidResponse }
        } else if let expectedFileID = fixedFileID ?? requiredFileID,
                  let effectiveFileID = next.effectiveFileID, effectiveFileID != expectedFileID {
            try? await stop(playerSeconds: nil)
            throw SiloClientError.playbackUnavailable
        }
        let media = try await client.playerPlan(next, sessionID: sessionID, fallbackFileID: currentPlan.fileID, forProfile: profile,
                                                roomReanchor: currentPlan.roomReanchorDuration != nil,
                                                ordinaryReanchor: ordinaryReanchorEnabled)
        if let validateLocalSeek {
            try validateLocalReplacement(media, decision: next, target: position)
            try await validateLocalSeek(media)
            guard !Task.isCancelled, await client.activeProfile == profile else { throw CancellationError() }
        } else if operation == .seekReanchor {
            guard media.roomReanchorDuration != nil, media.timelineOffset == currentPlan.timelineOffset
                    || SiloPlaybackPlan.hlsTransportMarker(in: media.url) != SiloPlaybackPlan.hlsTransportMarker(in: currentPlan.url)
            else { throw SiloClientError.incompatibleStream }
        }
        guard stopping == nil else { throw CancellationError() }
        decision = next
        currentPlan = media
        planAttemptID = UUID().uuidString.lowercased()
        return media
    }

    private func validateLocalReplacement(_ media: SiloPlaybackPlan, decision next: SiloPlaybackDecision.Plan,
                                          target: Double) throws {
        let noTracks = SiloPlaybackDecision.Tracks(audio: nil, subtitle: nil)
        guard let expectedDuration = currentPlan.ordinaryReanchorDuration,
              let actualDuration = media.ordinaryReanchorDuration, abs(expectedDuration - actualDuration) <= 0.5,
              media.startSeconds.isFinite, media.startSeconds >= 0, media.timelineOffset.isFinite,
              abs(media.sourcePosition(media.startSeconds) - target) < 0.4,
              SiloPlaybackPlan.hlsTransportMarker(in: media.url) != SiloPlaybackPlan.hlsTransportMarker(in: currentPlan.url),
              (next.selectedTracks ?? noTracks) == (decision.selectedTracks ?? noTracks),
              media.embeddedSubtitles.sidecar?.id == currentPlan.embeddedSubtitles.sidecar?.id,
              media.embeddedSubtitles.burnedSubtitleID == currentPlan.embeddedSubtitles.burnedSubtitleID else {
            throw SiloClientError.incompatibleStream
        }
    }

    func acknowledgeCreditSkip(_ marker: SiloPlaybackMarker, playerSeconds: Double, playerDuration: Double,
                               paused: Bool, for plan: SiloPlaybackPlan) async throws {
        try checkPlan(plan)
        let skip = SiloCreditSkip(marker: marker, offset: currentPlan.timelineOffset, playerDuration: playerDuration)
        guard creditTitleID != nil, skip.reachedTarget(playerSeconds: playerSeconds),
              markersByFileID[currentPlan.fileID]?.markers(sourceDuration: skip.sourceDuration).contains(marker) == true
        else { throw CancellationError() }

        try await progress(playerSeconds: playerSeconds, paused: paused, timeout: 5)
        try checkPlan(plan)
        if skip.isTerminal {
            terminalCreditPlan = plan.subtitleRevision
        } else {
            await recordCreditWatched()
        }
    }

    func markStoppedCreditSkip(for plan: SiloPlaybackPlan) async {
        guard !Task.isCancelled, terminalCreditPlan == plan.subtitleRevision,
              currentPlan.subtitleRevision == plan.subtitleRevision, stopRequiredConfirmation, let stopping,
              (try? await stopping.value) != nil else { return }
        await recordCreditWatched()
    }

    private func recordCreditWatched() async {
        guard !Task.isCancelled, !didAttemptCreditWatched, let creditTitleID else { return }
        didAttemptCreditWatched = true
        _ = try? await client.send(["watched", creditTitleID], method: "POST", retryUnauthorized: false,
                                   timeout: 5, forProfile: profile)
    }

    func progress(playerSeconds: Double, paused: Bool, timeout: TimeInterval? = nil) async throws {
        guard stopping == nil, !isReplanning, playerSeconds.isFinite else { return }
        let body = try sample(playerSeconds: playerSeconds, paused: paused)
        do {
            try await client.send(["playback", sessionID, "progress"], method: "POST", body: body, timeout: timeout, forProfile: profile)
        } catch SiloClientError.http(409) {
            guard stopping == nil, !isReplanning else { return }
            try await client.send(["playback", sessionID, "progress"], method: "POST",
                body: sample(playerSeconds: playerSeconds, paused: paused), timeout: timeout, forProfile: profile)
        }
    }

    func stop(playerSeconds: Double?, plan displayedPlan: SiloPlaybackPlan? = nil,
              requireConfirmedStop: Bool = false) async throws {
        if let stopping { return try await stopping.value }
        var fields: [String: Any] = ["installation_id": installationID, "stop_id": UUID().uuidString.lowercased()]
        if let playerSeconds, playerSeconds.isFinite, playerSeconds > 0 || sequence > 0 {
            let position = (displayedPlan ?? currentPlan).sourcePosition(playerSeconds)
            fields.merge(sampleFields(position: position, paused: false)) { _, new in new }
        }
        let body = try JSONSerialization.data(withJSONObject: fields)
        let client = client
        let sessionID = sessionID
        let profile = profile
        let releaseRoomLease = releaseRoomLease
        let task = Task {
            for attempt in 0...2 {
                do {
                    if let releaseRoomLease {
                        try await releaseRoomLease(sessionID, body)
                    } else {
                        try await client.send(["playback", sessionID], method: "DELETE", body: body, forProfile: profile)
                    }
                    return
                } catch SiloClientError.http(let status) where !requireConfirmedStop && (status == 404 || status == 410) {
                    return
                } catch {
                    let retryable: Bool
                    switch error {
                    case SiloClientError.http(let status): retryable = [408, 429].contains(status) || (500...599).contains(status)
                    case let network as URLError: retryable = network.code != .cancelled
                    default: retryable = false
                    }
                    guard retryable, attempt < 2 else { throw error }
                    try await Task.sleep(for: .seconds(attempt + 1))
                }
            }
        }
        stopping = task
        stopRequiredConfirmation = requireConfirmedStop
        try await task.value
    }

    private func sample(playerSeconds: Double, paused: Bool) throws -> Data {
        try JSONSerialization.data(withJSONObject: sampleFields(position: currentPlan.sourcePosition(playerSeconds), paused: paused))
    }

    private func sampleFields(position: Double, paused: Bool) -> [String: Any] {
        sequence += 1
        return ["installation_id": installationID, "sequence": sequence, "position": position, "is_paused": paused]
    }
}

private struct SiloPlaybackCapabilities: Decodable {
    let installationID: String
    let protocols: [Int]
    let allowed: Bool
    let features: [String]?
    var canPinFile: Bool { features?.contains("fixed_media_file_v1") == true }
    var canCoordinateRoomPlayback: Bool { features?.contains("watch_party_coordinator_v1") == true }
    var canReanchorSeek: Bool { features?.contains("seek_reanchor_v1") == true }

    enum CodingKeys: String, CodingKey {
        case installationID = "installation_id"
        case protocols = "protocol_versions"
        case allowed, features
    }
}

fileprivate struct SiloPlaybackDecision: Decodable {
    struct Tracks: Codable, Equatable, Sendable {
        struct Identity: Codable, Equatable, Sendable {
            let id: String
            let index: Int?
        }

        let audio: Identity?
        let subtitle: Identity?
    }

    struct Plan: Decodable, Sendable {
        struct Stream: Decodable, Sendable {
            let url: String
            let container: String?
            let streamProtocol: String?
            let headers: [String: String]?

            enum CodingKeys: String, CodingKey {
                case url, container, headers
                case streamProtocol = "protocol"
            }
        }

        struct Timeline: Decodable, Sendable {
            let start: Double?
            let offset: Double?
            let canSeekAnywhere: Bool?
            enum CodingKeys: String, CodingKey {
                case start = "player_start_seconds"
                case offset = "timeline_offset_seconds"
                case canSeekAnywhere = "can_seek_anywhere"
            }
        }

        struct Source: Decodable, Sendable {
            let duration: Double?
            enum CodingKeys: String, CodingKey { case duration = "duration_seconds" }
        }

        let id: String?
        let planID: String?
        let attemptKey: String?
        let selectedTracks: Tracks?
        let delivery: String
        let stream: Stream
        let timeline: Timeline?
        let source: Source?
        let subtitles: SiloSubtitleInventory?
        let effectiveFileID: String?

        enum CodingKeys: String, CodingKey {
            case id = "session_id"
            case planID = "plan_id"
            case attemptKey = "plan_attempt_key"
            case selectedTracks = "selected_tracks"
            case subtitles = "subtitle"
            case effectiveFileID = "effective_media_file_id"
            case delivery, stream, timeline, source
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decodeIfPresent(String.self, forKey: .id)
            planID = try fields.decodeIfPresent(String.self, forKey: .planID)
            attemptKey = try fields.decodeIfPresent(String.self, forKey: .attemptKey)
            selectedTracks = try fields.decodeIfPresent(Tracks.self, forKey: .selectedTracks)
            delivery = try fields.decode(String.self, forKey: .delivery)
            stream = try fields.decode(Stream.self, forKey: .stream)
            timeline = try fields.decodeIfPresent(Timeline.self, forKey: .timeline)
            source = try? fields.decode(Source.self, forKey: .source)
            subtitles = try? fields.decode(SiloSubtitleInventory.self, forKey: .subtitles)
            effectiveFileID = try? fields.identifier(forKey: .effectiveFileID)
        }

        func selectedAudioID(for fileID: String) -> String? {
            guard let audio = selectedTracks?.audio else { return nil }
            let prefix = "file:\(fileID):audio:"
            guard audio.id.hasPrefix(prefix), let ordinal = Int(audio.id.dropFirst(prefix.count)), ordinal >= 0,
                  audio.id == prefix + String(ordinal), audio.index == nil || audio.index == ordinal else { return nil }
            return audio.id
        }

        var isCompatible: Bool {
            let container = stream.container?.lowercased()
            switch delivery {
            case "original_http": return ["mp4", "mov", "m4v"].contains(container ?? "")
            case "server_remux_hls", "server_transcode_hls":
                return stream.streamProtocol == "hls" || ["hls", "mp4", "ts", "fmp4", "mpegts"].contains(container ?? "")
            default: return false
            }
        }

        var chromecastContentType: String? {
            switch delivery {
            case "original_http":
                switch stream.container?.lowercased() {
                case "mp4", "m4v": return "video/mp4"
                case "webm": return "video/webm"
                default: return nil
                }
            case "server_remux_hls", "server_transcode_hls": return isCompatible ? "application/x-mpegURL" : nil
            default: return nil
            }
        }
    }

    let id: String?
    let outcome: String
    let plan: Plan?
    enum CodingKeys: String, CodingKey {
        case id = "session_id"
        case outcome
        case plan = "playback_plan"
    }
}

private enum SiloPlaybackRequest {
    enum Operation: String {
        case qualityChange = "quality_change"
        case trackChange = "track_change"
        case seekReanchor = "seek_reanchor"
    }

    static func replan(start: Data, operation: Operation, planID: String, attemptKey: String, planAttemptID: String,
                       position: Double, selectedTracks: SiloPlaybackDecision.Tracks?, ceiling: Int?) throws -> Data {
        guard let initial = try JSONSerialization.jsonObject(with: start) as? [String: Any] else {
            throw SiloClientError.invalidResponse
        }
        let echoed = ["protocol_version", "client_features", "playback_attempt_id", "metered",
                      "client_capabilities", "client_playback_context", "installation_id"]
        var body = initial.filter { echoed.contains($0.key) }
        body["operation"] = operation.rawValue
        body["quality_preference"] = "auto"
        body["replan_request_id"] = UUID().uuidString.lowercased()
        body["failed_plan_id"] = planID
        body["plan_attempt_id"] = planAttemptID
        body["plan_attempt_key"] = attemptKey
        body["attempted_plan_keys"] = [String]()
        body["attempt_count"] = 1
        body["position_seconds"] = position
        body["bandwidth_cap_kbps"] = ceiling
        let tracks = selectedTracks ?? SiloPlaybackDecision.Tracks(audio: nil, subtitle: nil)
        body["selected_tracks"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(tracks))
        return try JSONSerialization.data(withJSONObject: body)
    }

    static func body(installationID: String, fileID: String, profileID: String, start: Double,
                     formFactor: String, fixedFile: Bool, chromecast: Bool, tracks: PlaybackTrackSelection?,
                     roomReanchor: Bool = false) throws -> Data {
        // Declare only AVPlayer's baseline support. A server can remux or transcode other sources to HLS.
        let video = chromecast ? ["h264", "vp8", "vp9"] : ["h264", "hevc"]
        let audio = chromecast ? ["aac", "mp3", "vorbis", "opus"] : ["aac", "ac3", "eac3", "alac", "mp3"]
        let direct = chromecast ? ["mp4", "m4v", "webm"] : ["mp4", "mov", "m4v"]
        func delivery(containers: [String], supported: Bool, video: [String], audio: [String], features: [String] = []) -> [String: Any] {
            let subtitles = ["embedded_text": false, "sidecar_text": supported && !chromecast, "ass_styling": false,
                             "embedded_bitmap": false, "sidecar_bitmap": false, "font_attachments": false]
            return ["enabled": supported, "supported_on_device": supported, "containers": containers,
             "video_codecs": video, "audio_decode_codecs": audio, "audio_passthrough_codecs": [String](),
             "subtitles": subtitles, "features": features, "auth_header_refresh": false,
             "validated_claims": [String](), "transformations": [String]()]
        }
        var codecCapabilities: [String: Any] = [
            "video_evidence": "declared", "audio_evidence": "declared", "codecs_video": video,
            "codecs_video_hardware": video, "codecs_audio": audio, "containers": direct, "hdr": false
        ]
        if chromecast { codecCapabilities["max_resolution"] = "1080p" }
        #if os(tvOS)
        let platform = "tvos"
        #else
        let platform = "ios"
        #endif
        let context: [String: Any] = [
            "protocol_version": 3, "form_factor": chromecast ? "tv" : formFactor,
            "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            "device": ["platform": chromecast ? "chromecast" : platform, "manufacturer": chromecast ? "Google" : "Apple"],
            "output": ["display": ["hdr_evidence": "unknown"]],
            "deliveries": ["original_http": delivery(containers: direct, supported: tracks == nil, video: video, audio: audio),
                           "progressive": delivery(containers: [], supported: false, video: video, audio: audio),
                           "hls": delivery(containers: ["hls"], supported: true,
                                           video: chromecast ? ["h264"] : video, audio: chromecast ? ["aac", "mp3"] : audio,
                                           features: roomReanchor ? ["hls_transport_marker_v1"] : [])]
        ]
        var fields: [String: Any] = [
            "protocol_version": 3, "client_features": ["playback_plan_v3"], "installation_id": installationID,
            "file_id": fileID, "profile_id": profileID, "playback_attempt_id": UUID().uuidString.lowercased(),
            "quality_preference": "auto", "subtitle_fidelity_preference": "compatible", "metered": false,
            "client_capabilities": codecCapabilities, "client_playback_context": context,
            "start_position": start.isFinite ? max(0, start) : 0
        ]
        if fixedFile { fields["allow_alternate_versions"] = false }
        if let audio = tracks?.audioIndex { fields["audio_track_index"] = audio }
        if case .track(let subtitle) = tracks?.subtitles { fields["subtitle_track_index"] = subtitle }
        return try JSONSerialization.data(withJSONObject: fields)
    }
}
