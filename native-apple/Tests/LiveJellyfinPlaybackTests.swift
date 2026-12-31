import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class LiveJellyfinPlaybackTests: XCTestCase {
    #if os(iOS)
    @MainActor
    func testIPhoneJellyfinScrubHoldRejectsStaleProfileAndEndsWithPlayback() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_IPHONE_SCRUB_PAUSE"] == "lifecycle",
              let sourceID = environment["MOONFIN_TV_PLAYBACK_INFO_SOURCE"] else {
            throw XCTSkip("Run the disposable iPhone Jellyfin scrub lifecycle fixture.")
        }
        let (server, media) = try await fixture(named: "Playback Diagnostics Fixture")
        var request = request(for: media, on: server)
        request.mediaSourceID = sourceID
        request.resumeTicks = 350_000_000
        let playback = NativePlayerSession(request: request)
        defer { playback.stop() }

        var profileRevision = 0
        func storyboard() -> VideoTimelineStoryboardSource? {
            let revision = profileRevision
            return playback.jellyfinTimelineStoryboard { profileRevision == revision }
        }
        func startPlaying() async throws -> VideoTimelineStoryboardSource {
            await playback.start()
            try await waitForPlayback(playback) {
                $0 >= 35 && playback.player.timeControlStatus == .playing && storyboard() != nil
            }
            return try XCTUnwrap(storyboard())
        }
        func beginAvailablePreview(_ source: VideoTimelineStoryboardSource) async throws -> (VideoTimelineScrubActions, UUID) {
            let actions = try XCTUnwrap(source.scrubActions)
            let id = try XCTUnwrap(actions.begin())
            let image = await source.thumbnail(25)
            XCTAssertNotNil(image, "The selected Jellyfin edition must supply the actual tile.")
            return (actions, id)
        }

        let live = try await startPlaying()
        let sourceEnd = try XCTUnwrap(live.sourceDuration)
        let tiles = await live.filmstrip([-15, 0, 15, 30, sourceEnd, sourceEnd + 15])
        XCTAssertEqual(Set(tiles.keys), [0, 15, 30, sourceEnd], "Filmstrip leaves its out-of-range neighbors empty.")
        let (stale, staleID) = try await beginAvailablePreview(live)
        profileRevision += 1
        let staleTiles = await live.filmstrip([15, 30, 45])
        XCTAssertTrue(staleTiles.isEmpty, "A stale profile must not expose even cached movie tiles.")
        stale.previewReady(staleID)
        let original = playback.navigationPosition
        try await waitForPlayback(playback) { $0 > original + 0.3 && playback.player.timeControlStatus == .playing }
        await stale.seek(staleID, 25)
        XCTAssertGreaterThan(playback.navigationPosition, 35, "A stale profile must not seek the original player.")

        let current = try XCTUnwrap(storyboard())
        let (close, closeID) = try await beginAvailablePreview(current)
        close.previewReady(closeID)
        try await waitForPlayback(playback) { _ in playback.player.timeControlStatus == .paused }
        playback.stop()
        close.cancel(closeID)
        XCTAssertEqual(playback.player.timeControlStatus, .paused, "Close must discard the temporary resume intent.")

        let replay = try await startPlaying()
        let (end, endID) = try await beginAvailablePreview(replay)
        end.previewReady(endID)
        try await waitForPlayback(playback) { _ in playback.player.timeControlStatus == .paused }
        let duration = try XCTUnwrap(playback.navigationDuration)
        await end.seek(endID, duration)
        XCTAssertTrue(playback.isFinished)
        XCTAssertEqual(playback.player.timeControlStatus, .paused, "Reaching the end must discard the temporary resume intent.")
    }
    #endif

    @MainActor
    func testDirectPlayAppliesLiveJellyfinEDLAndSavesProgress() async throws {
        let (server, media) = try await fixture(named: "Moonfin EDL Fixture")
        _ = try await server.send(server.request(for: .played(media.id, enabled: false)))
        let baseline = try await server.item(media.id)
        XCTAssertEqual(baseline.userData?.positionTicks ?? 0, 0)
        let request = request(for: media, on: server)
        let service = PlaybackServer(request: request, baseURL: server.session.baseURL)
        let stream = try await service.resolve()
        XCTAssertEqual(stream.method, "DirectPlay")
        let sourceID = try XCTUnwrap(stream.sourceID)
        let export = try await JellyfinEdlService(
            serverURL: server.session.baseURL, authorization: server.session.authorization
        ).load(itemID: media.id, mediaSourceID: sourceID)
        let policy = try XCTUnwrap(export, "The running Jellyfin plugin should export the selected media version’s sidecar.")
        XCTAssertEqual(policy.skipTarget(at: 2), 4)
        XCTAssertTrue(policy.shouldMute(at: 5))
        XCTAssertEqual(policy.skipTarget(at: 13), 14)

        let playback = NativePlayerSession(request: request)
        defer { playback.stop() }
        await playback.start()
        XCTAssertGreaterThanOrEqual(playback.player.currentTime().seconds, 3.95)
        try await waitForPlayback(playback) { $0 >= 4 && $0 < 8 && playback.player.isMuted }

        // Cue just ahead of the second cut, then let AVPlayer run across its boundary.
        playback.player.pause()
        let sought = await playback.player.seek(
            to: CMTime(seconds: 11, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        XCTAssertTrue(sought)
        try await waitForPlayback(playback) { $0 >= 10.8 && $0 < 12 && !playback.player.isMuted }
        playback.player.play()
        var enteredCommercial = false
        try await waitForPlayback(playback) { time in
            if (12.45..<13.8).contains(time) { enteredCommercial = true }
            return time >= 14 && time < 16 && !playback.player.isMuted
        }
        XCTAssertFalse(enteredCommercial, "Playback should jump across the commercial rather than run through it.")

        playback.stop()
        let stored = try await waitForPosition(media, on: server, in: 130_000_000...160_000_000)
        XCTAssertGreaterThan(stored, 130_000_000)
    }

    @MainActor
    func testLiveJellyfinRateKeepsTheEditedSourceAndReportSession() async throws {
        let (server, media) = try await fixture(named: "Moonfin EDL Fixture")
        var playbackRequest = request(for: media, on: server)
        playbackRequest.resumeTicks = 110_000_000
        let speedSelection = PlaybackVideoSpeedSelection()
        let playback = NativePlayerSession(request: playbackRequest, videoSpeedSelection: speedSelection)
        defer { playback.stop() }
        await playback.start()
        let session = try XCTUnwrap(playback.resolvedPlaySessionID)
        try await waitForPlayback(playback) {
            (10.95..<11.7).contains($0) && playback.offersVideoPlaybackSpeed && playback.player.rate > 0
        }
        playback.player.pause()
        let held = playback.navigationPosition
        playback.setVideoPlaybackSpeed(.oneAndAHalf)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(playback.player.rate, 0)
        XCTAssertEqual(playback.navigationPosition, held, accuracy: 0.05)
        playback.player.play()
        try await waitForPlayback(playback) {
            (14..<15.65).contains($0) && playback.player.rate == 1.5
        }
        XCTAssertEqual(playback.resolvedPlaySessionID, session)
        let stoppedAt = playback.navigationPosition
        playback.stop()
        let expected = Int64(stoppedAt * 10_000_000)
        let stored = try await waitForPosition(media, on: server, in: (expected - 1_000_000)...(expected + 2_000_000))
        XCTAssertEqual(Double(stored) / 10_000_000, stoppedAt, accuracy: 0.2)
    }

    @MainActor
    func testUnpauseRewindKeepsTheLiveJellyfinSessionAndReportsTheEditedSourceTime() async throws {
        let (server, media) = try await fixture(named: "Moonfin EDL Fixture")
        var playbackRequest = request(for: media, on: server)
        playbackRequest.resumeTicks = 180_000_000
        playbackRequest.unpauseRewind = .five
        let playback = NativePlayerSession(request: playbackRequest)
        defer { playback.stop() }
        await playback.start()
        let playSession = try XCTUnwrap(playback.resolvedPlaySessionID)
        for attempt in 0..<4 {
            if attempt > 0 { await playback.seekFromNavigation(to: 18) }
            try await waitForPlayback(playback) { (17.95..<19).contains($0) && playback.player.rate > 0 }
            playback.player.pause()
            try await waitForPlayback(playback) { $0 >= 17.95 && playback.player.timeControlStatus == .paused }
            playback.player.play()
            try await waitForPlayback(playback) { (13.95..<15.5).contains($0) && playback.player.rate > 0 }
            XCTAssertEqual(playback.resolvedPlaySessionID, playSession)
        }

        playback.stop()
        let position = try await waitForPosition(media, on: server, in: 139_500_000...155_000_000)
        XCTAssertGreaterThanOrEqual(position, 139_500_000)
    }

    @MainActor
    func testForcedLiveJellyfinTranscodeKeepsEDLOnTheSourceTimeline() async throws {
        let (server, media) = try await fixture(named: "Moonfin EDL Fixture")
        let playback = NativePlayerSession(request: request(for: media, on: server))
        defer { playback.stop() }
        await playback.start(transcode: true)
        try await waitForPlayback(playback) { $0 >= 4 && $0 < 8 && playback.player.isMuted }
        let asset = try XCTUnwrap(playback.player.currentItem?.asset as? AVURLAsset)
        XCTAssertEqual(asset.url.pathExtension, "m3u8")
        try await waitForPlayback(playback) { $0 >= 8.1 && !playback.player.isMuted }
    }

    @MainActor
    func testLiveJellyfinProfile7PlaysTheHEVCHDR10BaseOnTheSourceClock() async throws {
        let environment = ProcessInfo.processInfo.environment
        let fixtureTitle = environment["MOONFIN_LIVE_JELLYFIN_PROFILE_SEVEN_TITLE"]
        guard fixtureTitle != nil || environment["MOONFIN_LIVE_JELLYFIN_PROFILE7"] == "1" else {
            throw XCTSkip("Run with the synthetic Jellyfin Dolby Vision Profile 7 fixture.")
        }
        let (server, media) = try await fixture(named: fixtureTitle ?? "Moonfin Profile 7 Fixture")
        let playback = NativePlayerSession(request: request(for: media, on: server))
        defer { playback.stop() }
        await playback.start()
        try await waitForPlayback(playback) { $0 > 0.15 && $0 < 5 }
        let asset = try XCTUnwrap(playback.player.currentItem?.asset as? AVURLAsset)
        let query = try XCTUnwrap(URLComponents(url: asset.url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(asset.url.pathExtension, "m3u8")
        XCTAssertEqual(query.first { $0.name.caseInsensitiveCompare("SegmentContainer") == .orderedSame }?.value, "mp4")
        let (data, response) = try await PlaybackHTTP.data(for: URLRequest(url: asset.url))
        XCTAssertEqual(response.statusCode, 200)
        let manifest = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(manifest.contains("hvc1"))
        XCTAssertTrue(manifest.contains("VIDEO-RANGE=PQ"))
        XCTAssertFalse(manifest.contains("dvh1.07"))
        let runtime = try await activeTranscoding(on: server, itemID: media.id)
        #if targetEnvironment(simulator)
        // Jellyfin advertises an SDR fallback for clients that cannot play HDR.
        let usesSimulatorSDRFallback = !AVPlayer.eligibleForHDRPlayback && runtime.videoCodec == "h264"
        #else
        let usesSimulatorSDRFallback = false
        #endif
        if usesSimulatorSDRFallback {
            XCTAssertTrue(manifest.contains("VIDEO-RANGE=SDR"))
            XCTAssertFalse(runtime.isVideoDirect)
        } else {
            XCTAssertEqual(runtime.videoCodec, "hevc")
            XCTAssertTrue(runtime.isVideoDirect)
        }
        XCTAssertTrue(runtime.isAudioDirect)
        if let configuredChannels = environment["MOONFIN_LIVE_JELLYFIN_PROFILE_SEVEN_AUDIO_CHANNELS"] {
            let channels = try XCTUnwrap(Int(configuredChannels))
            XCTAssertEqual(runtime.audioChannels, channels)
        }
        let playSession = try XCTUnwrap(playback.resolvedPlaySessionID)
        let policy = try await JellyfinEdlService(serverURL: server.session.baseURL, authorization: server.session.authorization)
            .load(itemID: media.id, mediaSourceID: query.first { $0.name.caseInsensitiveCompare("MediaSourceId") == .orderedSame }?.value)
        if fixtureTitle != nil {
            let edits = try XCTUnwrap(policy, "The generated Profile 7 fixture must include an EDL.")
            XCTAssertEqual(edits.skipTarget(at: 2), 4)
            XCTAssertTrue(edits.shouldMute(at: 6))
            XCTAssertEqual(edits.skipTarget(at: 13), 14)
        }
        await playback.seekFromNavigation(to: 6)
        try await waitForPlayback(playback) { time in
            (5.9..<9).contains(time) && playback.player.isMuted == (policy?.shouldMute(at: time) ?? false)
        }
        XCTAssertEqual(playback.resolvedPlaySessionID, playSession)
    }

    @MainActor
    func testLiveJellyfinKeepsHEVCAndDolbyDigitalPlusForSurroundMKV() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_JELLYFIN_NATIVE_REMUX"] == "1" else {
            throw XCTSkip("Run with the synthetic Jellyfin surround MKV fixture.")
        }
        let (server, media) = try await fixture(named: "Moonfin HEVC Surround Fixture")
        let playback = NativePlayerSession(request: request(for: media, on: server))
        defer { playback.stop() }
        await playback.start()
        try await waitForPlayback(playback) { $0 > 0.15 && $0 < 5 }
        let asset = try XCTUnwrap(playback.player.currentItem?.asset as? AVURLAsset)
        let query = try XCTUnwrap(URLComponents(url: asset.url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.first { $0.name.caseInsensitiveCompare("SegmentContainer") == .orderedSame }?.value, "mp4")
        let (data, response) = try await PlaybackHTTP.data(for: URLRequest(url: asset.url))
        XCTAssertEqual(response.statusCode, 200)
        let manifest = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(manifest.contains("hvc1"))
        XCTAssertTrue(manifest.contains("ec-3"))
        let runtime = try await activeTranscoding(on: server, itemID: media.id)
        XCTAssertEqual(runtime.audioCodec, "eac3")
        XCTAssertEqual(runtime.audioChannels, 6)
        XCTAssertTrue(runtime.isVideoDirect)
        XCTAssertTrue(runtime.isAudioDirect)
    }

    @MainActor
    func testLiveJellyfinKeepsAllEightChannelsOfAnAACSurroundTrack() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_JELLYFIN_NATIVE_REMUX"] == "1" else {
            throw XCTSkip("Run with the synthetic Jellyfin AAC 7.1 fixture.")
        }
        let (server, media) = try await fixture(named: "Moonfin HEVC AAC 7.1 Fixture")
        let playback = NativePlayerSession(request: request(for: media, on: server))
        defer { playback.stop() }
        await playback.start()
        try await waitForPlayback(playback) { $0 > 0.15 && $0 < 5 }
        let runtime = try await activeTranscoding(on: server, itemID: media.id)
        XCTAssertEqual(runtime.videoCodec, "hevc")
        XCTAssertEqual(runtime.audioCodec, "aac")
        XCTAssertEqual(runtime.audioChannels, 8)
        XCTAssertTrue(runtime.isVideoDirect)
        XCTAssertTrue(runtime.isAudioDirect)
    }

    @MainActor
    func testLiveJellyfinConvertsUnsupportedAudioWhileKeepingTheHEVCVideo() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_JELLYFIN_NATIVE_REMUX"] == "1" else {
            throw XCTSkip("Run with the synthetic Jellyfin unsupported-audio fixture.")
        }
        let (server, media) = try await fixture(named: "Moonfin HEVC Audio Fallback Fixture")
        let playback = NativePlayerSession(request: request(for: media, on: server))
        defer { playback.stop() }
        await playback.start()
        try await waitForPlayback(playback) { $0 > 0.15 && $0 < 5 }
        let asset = try XCTUnwrap(playback.player.currentItem?.asset as? AVURLAsset)
        let (data, response) = try await PlaybackHTTP.data(for: URLRequest(url: asset.url))
        XCTAssertEqual(response.statusCode, 200)
        let manifest = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(manifest.contains("hvc1"))
        XCTAssertTrue(manifest.contains("mp4a"))
        let runtime = try await activeTranscoding(on: server, itemID: media.id)
        XCTAssertEqual(runtime.videoCodec, "hevc")
        XCTAssertEqual(runtime.audioCodec, "aac")
        XCTAssertTrue(runtime.isVideoDirect)
        XCTAssertFalse(runtime.isAudioDirect)
    }

    private struct LiveTranscoding: Decodable {
        let videoCodec: String?
        let audioCodec: String?
        let audioChannels: Int?
        let isVideoDirect: Bool
        let isAudioDirect: Bool

        enum CodingKeys: String, CodingKey {
            case videoCodec = "VideoCodec", audioCodec = "AudioCodec", audioChannels = "AudioChannels"
            case isVideoDirect = "IsVideoDirect", isAudioDirect = "IsAudioDirect"
        }
    }

    private struct LiveSession: Decodable {
        struct Item: Decodable {
            let id: String
            enum CodingKeys: String, CodingKey { case id = "Id" }
        }

        let deviceID: String?
        let item: Item?
        let transcoding: LiveTranscoding?
        enum CodingKeys: String, CodingKey {
            case deviceID = "DeviceId", item = "NowPlayingItem", transcoding = "TranscodingInfo"
        }
    }

    private func activeTranscoding(on server: MediaServer, itemID: String) async throws -> LiveTranscoding {
        // Each fixture signs in with a new device ID and plays a single title.
        let deviceID = server.session.deviceID
        let request = try server.request(path: ["Sessions"], query: [URLQueryItem(name: "deviceId", value: deviceID)])
        for _ in 0..<25 {
            let sessions = try JSONDecoder().decode([LiveSession].self, from: await server.send(request))
            if let runtime = sessions.first(where: { $0.deviceID == deviceID && $0.item?.id == itemID })?.transcoding {
                return runtime
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw PlaybackFailure("The fixture did not report the encoder runtime for this playback device.")
    }

    @MainActor
    func testLiveJellyfinMissingEDLStartsPlaybackNormally() async throws {
        let (server, media) = try await fixture(named: "Moonfin Plain Fixture")
        let request = request(for: media, on: server)
        let service = PlaybackServer(request: request, baseURL: server.session.baseURL)
        let stream = try await service.resolve()
        let export = try await JellyfinEdlService(
            serverURL: server.session.baseURL, authorization: server.session.authorization
        ).load(itemID: media.id, mediaSourceID: stream.sourceID)
        XCTAssertNil(export)

        let playback = NativePlayerSession(request: request)
        defer { playback.stop() }
        await playback.start()
        try await waitForPlayback(playback) { $0 > 0.15 && $0 < 3 && !playback.player.isMuted }
    }

    @MainActor
    func testLiveJellyfinDirectPlayRendersExternalTextSubtitles() async throws {
        let (server, media) = try await fixture(named: "Moonfin Plain Fixture")
        let request = request(for: media, on: server)
        let transport = PlaybackServer(request: request, baseURL: server.session.baseURL)
        let stream = try await transport.resolve()
        XCTAssertEqual(stream.method, "DirectPlay")
        let expectedTrack = try XCTUnwrap(stream.externalSubtitles.first)

        let playback = NativePlayerSession(request: request)
        defer { playback.stop() }
        await playback.start()
        let track = try XCTUnwrap(playback.externalSubtitleTracks.first(where: { $0.id == expectedTrack.id }))
        playback.selectExternalSubtitle(track.id)
        try await waitForPlayback(playback) { time in
            (1.5..<9).contains(time) && playback.subtitleText == "Live subtitle cue"
        }
        await playback.seekFromNavigation(to: 10)
        XCTAssertNil(playback.subtitleText)
    }

    @MainActor
    func testLiveJellyfinRendersTwoExternalTextTracksAcrossEDLEdits() async throws {
        let (server, media) = try await fixture(named: "Moonfin EDL Fixture")
        let request = request(for: media, on: server)
        let playback = NativePlayerSession(request: request, startsPaused: true)
        defer { playback.stop() }
        await playback.start()
        XCTAssertGreaterThanOrEqual(playback.player.currentTime().seconds, 3.95)

        let tracks = playback.externalSubtitleTracks.sorted { $0.title < $1.title }
        XCTAssertEqual(tracks.count, 2)
        let english = try XCTUnwrap(tracks.first { $0.title.localizedCaseInsensitiveContains("English") })
        let french = try XCTUnwrap(tracks.first { $0.title.localizedCaseInsensitiveContains("French") })
        let item = try XCTUnwrap(playback.player.currentItem)
        let selection = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(selection)
        let option = try XCTUnwrap(group.options.first)
        item.select(option, in: group)
        playback.selectSecondaryExternalSubtitle(french.id)
        await playback.seekFromNavigation(to: 6)
        try await waitForPlayback(playback) { _ in playback.secondarySubtitleText == "EDL French" }
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: group), option)
        XCTAssertNil(playback.subtitleText)

        playback.selectExternalSubtitle(english.id)
        try await waitForPlayback(playback) { time in
            time >= 5.9 && playback.player.isMuted &&
              playback.subtitleText == "EDL English" && playback.secondarySubtitleText == "EDL French"
        }

        await playback.seekFromNavigation(to: 12.5)
        XCTAssertGreaterThanOrEqual(playback.player.currentTime().seconds, 13.95)
        XCTAssertEqual(playback.subtitleText, "EDL English after")
        XCTAssertEqual(playback.secondarySubtitleText, "EDL French after")
        XCTAssertFalse(playback.player.isMuted)
        playback.selectSecondaryExternalSubtitle(nil)
        XCTAssertNil(playback.secondarySubtitleText)
        XCTAssertEqual(playback.subtitleText, "EDL English after")
    }

    #if os(iOS)
    @MainActor
    func testLiveJellyfinDownloadRendersCachedExternalCaptionWithoutServerPlayback() async throws {
        let (server, media) = try await fixture(named: "Moonfin Plain Fixture")
        let session = server.session
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloads = DownloadLibrary(folder: folder)
        let version = try await server.item(media.id).mediaSources?.first
        let request = try server.downloadRequest(for: media.id, mediaSourceID: version?.id)
        downloads.download(itemID: media.id, title: media.name, accountID: session.accountID, request: request,
                           runtimeTicks: media.runtimeTicks, mediaType: media.type, mediaSourceID: version?.id)
        for _ in 0..<100 where !downloads.transfers.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        await downloads.restoreOfflineSubtitles(session: session)
        let reopened = DownloadLibrary(folder: folder)
        let item = try XCTUnwrap(reopened.items(for: session.accountID).first)
        var local = PlaybackRequest(title: media.name, itemID: media.id, serverURL: nil,
                                    userID: "", authorization: "", accessToken: "", usesJellyfinEDL: false,
                                    runtimeTicks: media.runtimeTicks, localURL: reopened.file(for: item))
        local.offlineSubtitles = reopened.offlineSubtitles(for: item)
        let track = try XCTUnwrap(local.offlineSubtitles.first)
        let playback = NativePlayerSession(request: local)
        defer { playback.stop() }
        await playback.start()
        playback.selectExternalSubtitle(track.id)
        try await waitForPlayback(playback) { time in
            (1.5..<9).contains(time) && playback.subtitleText == "Live subtitle cue"
        }
        await playback.seekFromNavigation(to: 10)
        XCTAssertNil(playback.subtitleText)
    }

    @MainActor
    func testSeedStockMobileBitmapViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let origin = URL(string: address), origin.host() == "127.0.0.1",
              let owner = environment["MOONFIN_MOBILE_PGS_OWNER"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin Mobile PGS viewer.")
        }
        let username = try XCTUnwrap(environment["MOONFIN_EDITION_USER"])
        let password = try XCTUnwrap(environment["MOONFIN_EDITION_PASSWORD"])
        let defaults = UserDefaults.standard
        let accounts = Accounts(demo: false, defaults: defaults)
        let session = try await MediaServer.signIn(baseURL: origin, kind: .jellyfin, username: username,
                                                   password: password, deviceID: accounts.deviceID)
        XCTAssertEqual(session.userID, owner)
        XCTAssertEqual(session.userName, username)
        try AccountKeychain().save([session])
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(AccountStartupBehavior.lastUsed.rawValue, forKey: "startupAccountBehavior")
        defaults.set(session.accountID, forKey: "activeAccount")
    }

    // test/offline/download_subtitle_repair_test.dart and the embedded text extraction rules in download_service.dart.
    // test/offline/download_subtitle_repair_test.dart keeps an existing sidecar and requests the exact missing PGS stream.
    @MainActor
    func testSeedStockAlternateOriginalForOfflinePGS() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              environment["MOONFIN_EDITION_PGS_GATE"] != nil else {
            throw XCTSkip("Run the disposable stock offline PGS fixture.")
        }
        continueAfterFailure = false
        let user = try XCTUnwrap(environment["MOONFIN_EDITION_USER"])
        let password = try XCTUnwrap(environment["MOONFIN_EDITION_PASSWORD"])
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: user,
                                                   password: password, deviceID: "offline-pgs-seed")
        XCTAssertEqual(session.userID, environment["MOONFIN_EDITION_PGS_OWNER"])
        let itemID = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let sourceID = try XCTUnwrap(environment["MOONFIN_EDITION_PGS_SOURCE"])
        let textID = try XCTUnwrap(environment["MOONFIN_EDITION_PGS_TEXT"].flatMap(Int.init))
        XCTAssertNotEqual(itemID, sourceID)
        let server = MediaServer(session: session)
        let media = try await server.item(itemID)
        let source = try XCTUnwrap(media.mediaSources?.first { $0.id == sourceID })
        XCTAssertEqual(source.id, sourceID)
        let library = DownloadLibrary.production
        let request = try server.downloadRequest(for: itemID, mediaSourceID: sourceID, downloadFileItemID: sourceID)
        library.download(itemID: itemID, title: media.name, accountID: session.accountID, request: request,
                         runtimeTicks: media.runtimeTicks, mediaType: media.type, mediaSourceID: sourceID,
                         useBackgroundTransfer: false)
        let deadline = ContinuousClock.now + .seconds(30)
        while library.items(for: session.accountID).isEmpty, library.error == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        let saved = try XCTUnwrap(library.items(for: session.accountID).first, library.error ?? "The alternate MP4 must download.")
        XCTAssertEqual(saved.itemID, itemID)
        XCTAssertEqual(saved.mediaSourceID, sourceID)
        XCTAssertEqual(library.file(for: saved).pathExtension, "mp4")
        let asset = AVURLAsset(url: library.file(for: saved))
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)

        let client = PlaybackSubtitleClient(baseURL: session.baseURL, authorization: session.authorization,
                                            itemID: itemID, mediaSourceID: sourceID)
        let before = try await client.loadData(trackID: textID)
        XCTAssertEqual(try PlaybackSubtitleCues.readable(before).text(at: 3), "Z Alternate caption")
        await library.restoreOfflineSubtitles(accountID: session.accountID) { _, stored in
            XCTAssertTrue(stored.isEmpty)
            return [OfflineSubtitleDownload(id: textID, title: "Kept alternate French", data: before)]
        }
        let reopened = DownloadLibrary(folder: library.folder)
        let current = try XCTUnwrap(reopened.items(for: session.accountID).first)
        XCTAssertEqual(reopened.offlineSubtitles(for: current).map(\.id), [textID])
        reopened.savePosition(30_000_000, for: current)
        await reopened.refreshOfflinePlaybackProgress(session: session, includeSynced: false)
        await reopened.restoreOfflineSubtitles(session: session)
        let repaired = try XCTUnwrap(reopened.items(for: session.accountID).first)
        let kept = try XCTUnwrap(reopened.offlineSubtitles(for: repaired).first { $0.id == textID }?.localFile)
        XCTAssertEqual(try Data(contentsOf: kept), before)
        XCTAssertEqual(repaired.resumeTicks, 30_000_000)
    }

    @MainActor
    func testReportsAVKitEligibilityForStockEmbeddedPGSOriginalContainers() async throws {
        struct Probe: Decodable {
            let item: String
            let source: String
            let size: Int
        }
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let fixture = environment["MOONFIN_EDITION_EMBEDDED_ORIGINALS"] else {
            throw XCTSkip("Run the signed stock embedded-PGS AVKit audit.")
        }
        let user = try XCTUnwrap(environment["MOONFIN_EDITION_USER"])
        let password = try XCTUnwrap(environment["MOONFIN_EDITION_PASSWORD"])
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: user,
                                                   password: password, deviceID: "embedded-pgs-audit")
        let server = MediaServer(session: session)
        let probes = try JSONDecoder().decode([String: Probe].self, from: Data(fixture.utf8))
        XCTAssertNotNil(probes["mkv"], "At least the known embedded-PGS Matroska container must be indexed.")
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (format, probe) in probes.sorted(by: { $0.key < $1.key }) {
            let request = try server.downloadRequest(for: probe.item, mediaSourceID: probe.source, downloadFileItemID: probe.source)
            let original = try await server.send(request)
            XCTAssertEqual(original.count, probe.size)
            let local = folder.appending(path: "original.\(format)")
            try original.write(to: local)
            let asset = AVURLAsset(url: local)
            do {
                let isPlayable = try await asset.load(.isPlayable)
                let video = try await asset.loadTracks(withMediaType: .video).count
                let captions = try await asset.loadMediaSelectionGroup(for: .legible)?.options.count ?? 0
                let image: Bool
                if isPlayable, video > 0 {
                    let generator = AVAssetImageGenerator(asset: asset)
                    image = (try? await generator.image(at: CMTime(seconds: 2, preferredTimescale: 600))) != nil
                } else { image = false }
                print("Stock embedded PGS \(format) Original on signed AVKit: playable \(isPlayable), video tracks \(video), legible options \(captions), decoded local picture \(image).")
            } catch {
                let error = error as NSError
                print("Stock embedded PGS \(format) Original on signed AVKit: \(error.domain) \(error.code).")
            }
        }
    }

    @MainActor
    func testStockOffline4KBitmapRenderDoesNotBlockPlaybackActor() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_EDITION_PGS_LARGE"] == "1", let address = environment["MOONFIN_EDITION_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run the signed offline Jellyfin fixture with --large-frame.")
        }
        continueAfterFailure = false
        let owner = try XCTUnwrap(environment["MOONFIN_EDITION_PGS_OWNER"])
        let itemID = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let sourceID = try XCTUnwrap(environment["MOONFIN_EDITION_PGS_SOURCE"])
        let trackID = try XCTUnwrap(environment["MOONFIN_EDITION_PGS_TRACK"].flatMap(Int.init))
        let library = DownloadLibrary.production
        let record = try XCTUnwrap(library.items(for: "jellyfin|\(address)|\(owner)").first { $0.itemID == itemID })
        XCTAssertEqual(record.mediaSourceID, sourceID)
        let caption = try XCTUnwrap(library.offlineSubtitles(for: record).first { $0.id == trackID }?.localFile)
        let bitmap = try await PGSSubtitleTimeline.load(from: caption)
        let index = try XCTUnwrap(bitmap.frameIndex(at: 3))
        let rendered = try XCTUnwrap(bitmap.renderFrame(index))
        let size = try XCTUnwrap(rendered.pictures.first?.image)
        XCTAssertEqual(size.width, 3840)
        XCTAssertEqual(size.height, 2160)
        let original = PlaybackRequest(title: record.title, itemID: itemID, serverURL: nil, userID: owner,
                                       authorization: "", accessToken: "", usesJellyfinEDL: false,
                                       resumeTicks: 30_000_000, runtimeTicks: record.runtimeTicks,
                                       localURL: library.file(for: record), serverKind: .jellyfin)
        let session = NativePlayerSession(request: original, startsPaused: true)
        defer { session.stop() }
        await session.start()
        await session.seekFromNavigation(to: 3)
        let asset = try XCTUnwrap(session.player.currentItem)
        let clock = ContinuousClock()
        var times: [Int64] = []
        var inlinePublications = 0
        for _ in 0..<6 {
            let start = clock.now
            session.setExternalSubtitle(nil, bitmap: bitmap)
            let elapsed = start.duration(to: clock.now).components
            times.append(elapsed.seconds * 1_000_000 + elapsed.attoseconds / 1_000_000_000_000)
            if session.subtitleBitmap != nil { inlinePublications += 1 }
            session.setExternalSubtitle(nil)
        }
        print("Stock 3840x2160 PGS selection main-actor microseconds: \(times), inline frames: \(inlinePublications)")
        XCTAssertEqual(inlinePublications, 0, "Expanding a full-size stock PGS bitmap must not run inline on the playback actor.")

        session.setExternalSubtitle(nil, bitmap: bitmap)
        try await waitForPlayback(session) { (2.95..<3.1).contains($0) && session.subtitleBitmap != nil }
        XCTAssertEqual(session.subtitleBitmap?.pictures.first?.image.width, 3840)
        await session.seekFromNavigation(to: 14)
        XCTAssertNil(session.subtitleBitmap)
        await session.seekFromNavigation(to: 3)
        try await waitForPlayback(session) { (2.95..<3.1).contains($0) && session.subtitleBitmap != nil }
        XCTAssertTrue(session.player.currentItem === asset)
        XCTAssertEqual(session.player.rate, 0)
        session.selectExternalSubtitle(nil, explicitly: true)
        XCTAssertNil(session.subtitleBitmap)

        session.setExternalSubtitle(nil, bitmap: bitmap)
        session.selectExternalSubtitle(nil, explicitly: true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(session.subtitleBitmap, "Off revokes the in-flight bitmap before any background result can publish.")

        session.setExternalSubtitle(nil, bitmap: bitmap)
        session.stop()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(session.subtitleBitmap, "Closing a player with in-flight work must not restore its bitmap.")
    }

    @MainActor
    func testStockJellyfinRepairsEmbeddedTextForTheDownloadedAlternate() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard let title = environment["MOONFIN_REPAIR_CAPTION_TITLE"] else {
            throw XCTSkip("Run with the stock alternate edition fixture’s --repair-text option.")
        }
        let (server, media) = try await fixture(named: title)
        let session = server.session
        let savedSource = try XCTUnwrap(environment["MOONFIN_REPAIR_CAPTION_SOURCE"])
        let existingID = try XCTUnwrap(environment["MOONFIN_REPAIR_CAPTION_EXTERNAL"].flatMap(Int.init))
        let missingID = try XCTUnwrap(environment["MOONFIN_REPAIR_CAPTION_EMBEDDED"].flatMap(Int.init))
        XCTAssertEqual(media.id, environment["MOONFIN_REPAIR_CAPTION_ITEM"])
        XCTAssertNotEqual(media.id, savedSource)
        XCTAssertNotEqual(existingID, missingID)
        XCTAssertTrue(media.mediaSources?.contains { $0.id == savedSource } == true)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = DownloadLibrary(folder: folder)
        let request = try server.downloadRequest(for: media.id, mediaSourceID: savedSource, quality: .mobile360p)
        downloader.download(itemID: media.id, title: title, accountID: session.accountID, request: request,
                            runtimeTicks: media.runtimeTicks, mediaType: media.type,
                            mediaSourceID: savedSource, quality: .mobile360p)
        let deadline = ContinuousClock.now + .seconds(45)
        while ContinuousClock.now < deadline, !downloader.transfers.isEmpty, downloader.error == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        let initial = try XCTUnwrap(downloader.items(for: session.accountID).first, downloader.error ?? "The alternate download did not finish.")
        XCTAssertEqual(initial.itemID, media.id)
        XCTAssertEqual(initial.mediaSourceID, savedSource)
        XCTAssertEqual(initial.quality, .mobile360p)
        let asset = AVURLAsset(url: downloader.file(for: initial))
        let textGroup = try await asset.loadMediaSelectionGroup(for: .legible)
        XCTAssertTrue(textGroup?.options.isEmpty ?? true, "The converted file does not carry an embedded caption.")
        let video = try await asset.loadTracks(withMediaType: .video)
        let firstVideo = try XCTUnwrap(video.first)
        let dimensions = try await firstVideo.load(.naturalSize)
        XCTAssertEqual(dimensions.width, 320, "Stock conversion plays the selected alternate's picture.")

        let stock = PlaybackSubtitleClient(baseURL: session.baseURL, authorization: session.authorization,
                                           itemID: media.id, mediaSourceID: savedSource)
        let existingData = try await stock.loadData(trackID: existingID)
        XCTAssertEqual(try PlaybackSubtitleCues.readable(existingData).text(at: 3), "Z Alternate caption")
        await downloader.restoreOfflineSubtitles(accountID: session.accountID) { _, stored in
            XCTAssertTrue(stored.isEmpty)
            return [OfflineSubtitleDownload(id: existingID, title: "Kept alternate external text", data: existingData)]
        }
        let library = DownloadLibrary(folder: folder)
        let beforeRepair = try XCTUnwrap(library.items(for: session.accountID).first)
        XCTAssertEqual(library.offlineSubtitles(for: beforeRepair).map(\.id), [existingID])
        XCTAssertTrue(library.items(for: "another profile").isEmpty)
        await library.restoreOfflineSubtitles(session: session)
        let afterRepair = try XCTUnwrap(library.items(for: session.accountID).first)
        let tracks = library.offlineSubtitles(for: afterRepair)
        XCTAssertEqual(Set(tracks.map(\.id)), [existingID, missingID],
                       "The completed alternate must restore its missing server-extractable embedded text.")
        let existingURL = try XCTUnwrap(tracks.first { $0.id == existingID }?.localFile)
        let repairedURL = try XCTUnwrap(tracks.first { $0.id == missingID }?.localFile)
        XCTAssertEqual(try Data(contentsOf: existingURL), existingData)
        XCTAssertEqual(tracks.first { $0.id == existingID }?.title, "Kept alternate external text")

        var local = PlaybackRequest(title: title, itemID: media.id, serverURL: nil, userID: "",
                                    authorization: "", accessToken: "", usesJellyfinEDL: false,
                                    runtimeTicks: media.runtimeTicks, localURL: library.file(for: afterRepair))
        local.offlineSubtitles = tracks
        let playback = NativePlayerSession(request: local, startsPaused: true)
        defer { playback.stop() }
        await playback.start()
        playback.selectExternalSubtitle(missingID)
        await playback.seekFromNavigation(to: 3)
        try await waitForPlayback(playback) {
            (2.95..<3.1).contains($0) && playback.subtitleText == "Exact alternate embedded text"
        }
        playback.player.play()
        try await waitForPlayback(playback) {
            (3.2..<6).contains($0) && playback.player.rate > 0 && playback.subtitleText == "Exact alternate embedded text"
        }
        playback.stop()

        try FileManager.default.removeItem(at: repairedURL)
        await library.restoreOfflineSubtitles(session: session)
        XCTAssertFalse(FileManager.default.fileExists(atPath: repairedURL.path), "A completed repair is only checked once per run.")
        let nextLaunch = DownloadLibrary(folder: folder)
        await nextLaunch.restoreOfflineSubtitles(session: session)
        let restored = try XCTUnwrap(nextLaunch.items(for: session.accountID).first)
        XCTAssertEqual(Set(nextLaunch.offlineSubtitles(for: restored).map(\.id)), [existingID, missingID])
        XCTAssertEqual(try Data(contentsOf: existingURL), existingData)
    }
    #endif

    @MainActor
    func testLiveJellyfinChangesBitrateAndRestoresAutomaticWithOneOrderedPlaybackSequence() async throws {
        let (server, movie) = try await fixture(named: "Moonfin EDL Fixture")
        let trace = QualityTrace()
        let playback = NativePlayerSession(request: request(for: movie, on: server), serverFactory: { request, url in
            var server = PlaybackServer(request: request, baseURL: url)
            server.transport = { request in
                await trace.record(request)
                return try await PlaybackHTTP.data(for: request)
            }
            return server
        })
        defer { playback.stop() }
        await playback.start()
        try await waitForPlayback(playback) { $0 >= 4 }
        let initial = try XCTUnwrap(playback.resolvedPlaySessionID)
        playback.player.pause()
        await playback.seekFromNavigation(to: 5)
        XCTAssertTrue(playback.player.isMuted)

        try await playback.changeStreamingQuality(.mbps2)
        try await waitForPlayback(playback) { abs($0 - 5) < 0.5 }
        let limited = try XCTUnwrap(playback.resolvedPlaySessionID)
        XCTAssertNotEqual(limited, initial)
        XCTAssertEqual(playback.streamingQuality, .mbps2)
        XCTAssertTrue(playback.player.isMuted)
        XCTAssertEqual(playback.player.rate, 0)
        let item = try XCTUnwrap(playback.player.currentItem)
        let asset = try XCTUnwrap(item.asset as? AVURLAsset)
        XCTAssertEqual(asset.url.pathExtension, "m3u8")

        playback.player.play()
        try await waitForPlayback(playback) { $0 > 5.1 }
        let beforeAuto = playback.navigationPosition
        try await playback.changeStreamingQuality(.automatic)
        try await waitForPlayback(playback) { $0 >= beforeAuto - 0.25 && playback.player.rate > 0 }
        let automatic = try XCTUnwrap(playback.resolvedPlaySessionID)
        XCTAssertNotEqual(automatic, limited)
        XCTAssertEqual(playback.streamingQuality, .automatic)
        playback.player.pause()
        await playback.seekFromNavigation(to: 1)
        XCTAssertEqual(playback.navigationPosition, 4, accuracy: 0.25)
        XCTAssertTrue(playback.player.isMuted)
        playback.stop()

        let expected = ["start:\(initial)", "stop:\(initial)", "start:\(limited)", "stop:\(limited)", "release:\(limited)",
                        "start:\(automatic)", "stop:\(automatic)"]
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            let transitions = await trace.transitions
            if transitions.last == expected.last {
                XCTAssertEqual(transitions, expected)
                let versions = await trace.reportedVersions
                XCTAssertEqual(Set(versions).count, 1)
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        XCTFail("Playback reports did not finish in provider session order.")
    }

    private actor QualityTrace {
        private(set) var transitions: [String] = []
        private(set) var reportedVersions: [String] = []

        func record(_ request: URLRequest) {
            guard let url = request.url else { return }
            if request.httpMethod == "DELETE", url.path.hasSuffix("/Videos/ActiveEncodings"),
               let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "playSessionId" })?.value {
                transitions.append("release:\(id)")
            }
            guard let body = request.httpBody, let fields = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                  let id = fields["PlaySessionId"] as? String else { return }
            if let version = fields["MediaSourceId"] as? String { reportedVersions.append(version) }
            if url.path.hasSuffix("/Sessions/Playing") { transitions.append("start:\(id)") }
            if url.path.hasSuffix("/Sessions/Playing/Stopped") { transitions.append("stop:\(id)") }
        }
    }

    private func fixture(named name: String) async throws -> (MediaServer, MediaItem) {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_JELLYFIN_URL"] else {
            throw XCTSkip("Set MOONFIN_LIVE_JELLYFIN_URL to run the live Jellyfin integration tests.")
        }
        let url = try XCTUnwrap(URL(string: address), "Invalid live Jellyfin base URL.")
        let username = try XCTUnwrap(environment["MOONFIN_LIVE_JELLYFIN_USER"])
        let password = try XCTUnwrap(environment["MOONFIN_LIVE_JELLYFIN_PASSWORD"])
        let account = try await MediaServer.signIn(
            baseURL: url, kind: .jellyfin, username: username, password: password,
            deviceID: "moonfin-live-tests-\(UUID())"
        )
        let server = MediaServer(session: account)
        let result = try await server.page(.search(name))
        let title = try XCTUnwrap(result.items.first { $0.name == name }, "Fixture title missing from the live catalog.")
        return (server, try await server.item(title.id))
    }

    private func request(for media: MediaItem, on server: MediaServer) -> PlaybackRequest {
        PlaybackRequest(
            title: media.name, itemID: media.id, serverURL: server.session.baseURL,
            userID: server.session.userID, authorization: server.session.authorization,
            accessToken: server.session.token, usesJellyfinEDL: true, runtimeTicks: media.runtimeTicks,
            deviceID: server.session.deviceID, serverKind: .jellyfin
        )
    }

    @MainActor
    private func waitForPlayback(
        _ playback: NativePlayerSession, until matches: (Double) -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(20)
        while clock.now < deadline {
            if let prompt = playback.prompt { throw PlaybackFailure(prompt.message) }
            let time = playback.player.currentTime().seconds
            if playback.player.currentItem?.status == .readyToPlay, matches(time) {
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let time = playback.player.currentTime().seconds
        throw PlaybackFailure("Timed out waiting for playback at \(time)s (muted: \(playback.player.isMuted)).")
    }

    private func waitForPosition(
        _ media: MediaItem, on server: MediaServer, in expected: ClosedRange<Int64>
    ) async throws -> Int64 {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while clock.now < deadline {
            if let ticks = try await server.item(media.id).userData?.positionTicks, expected.contains(ticks) {
                return ticks
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw PlaybackFailure("Jellyfin did not store progress on the original media timeline.")
    }
}
