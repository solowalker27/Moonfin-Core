import AVFoundation
import XCTest
@testable import MoonfinNative

final class PlexMultipartTests: XCTestCase {
    // packages/server_plex/test/plex_playback_api_test.dart
    func testPlexResolvesTheSelectedPartAndKeepsTheWholeMovieDuration() async throws {
        let fixture = Self.payload(partDuration: 90_023)
        let catalog = try PlexCatalog.decodePlayback(fixture, preferredID: "31042")
        XCTAssertEqual(catalog.parts.map(\.key), ["/library/parts/first.mp4", "/library/parts/second.mp4"])
        XCTAssertEqual(catalog.parts.map(\.offset), [0, 90.023])
        XCTAssertEqual(catalog.runtime, 180.046)

        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let client = PlexStreamClient(baseURL: base, deviceID: "fixture", token: "", transport: { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/decision") {
                let query = Self.parameters(url)
                XCTAssertEqual(query["path"], "/library/metadata/23070")
                XCTAssertEqual(query["mediaIndex"], "0")
                XCTAssertEqual(query["partIndex"], "1")
                return Data("{}".utf8)
            }
            XCTAssertEqual(url.path, "/proxy/library/metadata/23070")
            return fixture
        })
        let request = Self.playbackRequest(base, resume: 120.023)
        let direct = try await client.resolve(request, forceTranscoding: false)
        XCTAssertEqual(direct.url.path, "/proxy/library/parts/second.mp4")
        XCTAssertEqual(direct.partIndex, 1)
        XCTAssertEqual(direct.partOffset, 90.023)
        XCTAssertEqual(direct.runtime, 180.046)
        let transcode = try await client.resolve(request, forceTranscoding: true)
        XCTAssertEqual(transcode.url.path, "/proxy/video/:/transcode/universal/start.m3u8")
        XCTAssertEqual(Self.parameters(transcode.url)["partIndex"], "1")
        XCTAssertEqual(transcode.partOffset, 90.023)
    }

    func testPremiereOnlyOffersAudioLanguagesUniquelyAvailableInEveryPartOfTheEdition() throws {
        func choices(_ data: Data) throws -> PlexPreplayAudio? {
            let movie = try XCTUnwrap(PlexCatalog.decodePage(data, endpoint: .detail("23070")).items.first)
            return movie.mediaSources?.first { $0.id == "31042" }?.plexPreplayAudio
        }
        let common = try XCTUnwrap(choices(Self.premierePayload()), "The selected split edition should offer common local audio.")
        XCTAssertEqual(common.partID, 401)
        XCTAssertEqual(common.choices.map(\.id), [11, 12])
        XCTAssertEqual(common.choices.map(\.language), ["en", "fr"])

        let ambiguous = try choices(Self.premierePayload(duplicateFrench: true))
        XCTAssertEqual(ambiguous?.choices.map(\.id), [11])
        XCTAssertNil(try choices(Self.premierePayload(secondPath: "/library/parts/402/second.mkv")))
        XCTAssertNil(try choices(Self.premierePayload(secondPath: "/library/parts/399/second.mp4")))
    }

    func testTranscodedPartsUseDistinctEncoderIdentitiesOnDecisionStartAndStop() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net"))
        let fixture = Self.payload(partDuration: 90_023)
        let log = TimelineLog()
        let client = PlexStreamClient(baseURL: base, deviceID: "fixture", token: "", transport: { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasPrefix("/library/metadata/") { return fixture }
            var event = Self.parameters(url)
            event["route"] = url.lastPathComponent
            await log.record(event)
            return Data("{}".utf8)
        })
        let request = Self.playbackRequest(base, resume: 0)
        let first = try await client.resolve(request, forceTranscoding: true)
        let media = try XCTUnwrap(first.plexMedia)
        let movieSession = try XCTUnwrap(first.sessionID)
        let second = try await client.resolvePart(1, of: media, playback: request, logicalSessionID: movieSession, transcode: true)
        let firstEncoder = try XCTUnwrap(first.encoderSessionID)
        let secondEncoder = try XCTUnwrap(second.encoderSessionID)
        XCTAssertNotEqual(firstEncoder, secondEncoder)
        XCTAssertNotEqual(firstEncoder, movieSession)
        XCTAssertEqual(second.sessionID, movieSession)
        for (stream, identifier) in [(first, firstEncoder), (second, secondEncoder)] {
            let start = Self.parameters(stream.url)
            XCTAssertEqual(start["session"], identifier)
            XCTAssertEqual(start["X-Plex-Session-Identifier"], identifier)
        }

        await client.release(first, isAudio: false)
        await client.report(.progress, playback: request, stream: second, seconds: 120.023, paused: false)
        await client.release(second, isAudio: false)

        let events = await log.events
        for route in ["decision", "stop"] {
            let matching = events.filter { $0["route"] == route }
            XCTAssertEqual(matching.compactMap { $0["session"] }, [firstEncoder, secondEncoder])
            XCTAssertEqual(matching.compactMap { $0["X-Plex-Session-Identifier"] }, [firstEncoder, secondEncoder])
        }
        let timeline = try XCTUnwrap(events.first { $0["route"] == "timeline" })
        XCTAssertEqual(timeline["X-Plex-Session-Identifier"], movieSession)
        XCTAssertEqual(timeline["time"], "120023")
        XCTAssertEqual(timeline["duration"], "180046")
    }

    func testPlexReportsRejectedStopAfterReleasingTheActiveHLSEncoder() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net"))
        let fixture = Self.payload(partDuration: 90_023)
        let log = TimelineLog()
        let request = Self.playbackRequest(base, resume: 0)
        let server = PlaybackServer(request: request, baseURL: base, plexTransport: { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasPrefix("/library/metadata/") { return fixture }
            var event = Self.parameters(url)
            event["route"] = url.lastPathComponent
            await log.record(event)
            if url.path == "/:/timeline" { throw URLError(.badServerResponse) }
            return Data("{}".utf8)
        })
        let stream = try await server.resolve(forceTranscoding: true)
        let encoderID = try XCTUnwrap(stream.encoderSessionID)
        let progress = await server.report(.progress, stream: stream, seconds: 41, paused: false, muted: false)
        let stopped = await server.report(.stop, stream: stream, seconds: 42, paused: false, muted: false)
        XCTAssertTrue(progress)
        XCTAssertFalse(stopped)
        let events = await log.events
        XCTAssertEqual(events.compactMap { $0["route"] }, ["decision", "timeline", "timeline", "stop"])
        XCTAssertEqual(events.suffix(3).compactMap { $0["state"] }, ["playing", "stopped"])
        XCTAssertEqual(events.last?["session"], encoderID)
    }

    func testPlexNextUpChecksTheSameListedDirectFileBeforeResolvingMedia() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net"))
        let original = "/library/parts/401/original.mp4"
        let candidates = [original, "/library/parts/401/changed.mp4"]
        for key in candidates {
            let fixture = """
            {"MediaContainer":{"Metadata":[{"type":"episode","ratingKey":"23070","grandparentRatingKey":"series","Media":[
              {"id":31042,"duration":86000,"Part":[{"id":401,"key":"\(key)","duration":86000}]}
            ]}]}}
            """
            let log = TimelineLog()
            var request = Self.playbackRequest(base, resume: 0)
            request.isEpisode = true
            request.episodeContext = PlaybackEpisodeContext(item: MediaItem(id: "23070", name: "Episode", type: "Episode", seriesID: "series"))
            request.requiredPlexNextUpFile = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: "31042", partID: 401, key: original))
            let server = PlaybackServer(request: request, baseURL: base, plexTransport: { request in
                let route = try XCTUnwrap(request.url?.path)
                await log.record(["route": route])
                return Data(fixture.utf8)
            })
            if key == original {
                let stream = try await server.resolve()
                XCTAssertEqual(stream.method, "DirectPlay")
                XCTAssertEqual(stream.url.path, original)
            } else {
                do {
                    _ = try await server.resolve()
                    XCTFail("The changed Plex file should not be substituted for the listed Next Up rendition.")
                } catch is PlaybackFailure {
                    // Exactly one authenticated metadata read was sufficient to reject the changed file.
                }
            }
            let events = await log.events
            XCTAssertEqual(events.compactMap { $0["route"] }, ["/library/metadata/23070"])
        }
    }

    func testIndexedPlexPreviewResolvesTheExactVersionFileAndSourceTime() throws {
        let metadata = """
        {"MediaContainer":{"Metadata":[{"type":"movie","ratingKey":"23070","Media":[
          {"id":31042,"Part":[
            {"id":401,"key":"/library/parts/401/a.mkv","duration":20021,"indexes":"sd"},
            {"id":402,"key":"/library/parts/402/b.mkv","duration":24021,"indexes":"sd"}]},
          {"id":31043,"duration":19000,"Part":[
            {"id":403,"key":"/library/parts/403/alternate.mkv","duration":19000,"indexes":"sd"}]}
        ]}]}}
        """
        func media(_ metadata: String, source: String = "31042") throws -> PlexCatalog.Playable {
            try PlexCatalog.decodePlayback(Data(metadata.utf8), preferredID: source)
        }
        let split = try media(metadata)
        XCTAssertEqual(split.indexedPreviewPath(itemID: "23070", sourcePosition: 0), "/library/parts/401/indexes/sd/0")
        XCTAssertEqual(split.indexedPreviewPath(itemID: "23070", sourcePosition: 20.020), "/library/parts/401/indexes/sd/20020")
        XCTAssertEqual(split.indexedPreviewPath(itemID: "23070", sourcePosition: 20.021), "/library/parts/402/indexes/sd/0")
        XCTAssertEqual(split.indexedPreviewPath(itemID: "23070", sourcePosition: 34.021), "/library/parts/402/indexes/sd/14000")
        XCTAssertEqual(split.indexedPreviewPath(itemID: "23070", sourcePosition: 44.042), "/library/parts/402/indexes/sd/24020")
        XCTAssertNil(split.indexedPreviewPath(itemID: "23071", sourcePosition: 20.021))
        for invalid in [-1, Double.nan, Double.infinity, 44.043] {
            XCTAssertNil(split.indexedPreviewPath(itemID: "23070", sourcePosition: invalid))
        }
        let alternate = try media(metadata, source: "31043")
        XCTAssertEqual(alternate.indexedPreviewPath(itemID: "23070", sourcePosition: 14), "/library/parts/403/indexes/sd/14000")
        let unindexed = try media(metadata.replacingOccurrences(of: #""duration":24021,"indexes":"sd""#,
                                                                 with: #""duration":24021,"indexes":"other""#))
        XCTAssertEqual(unindexed.indexedPreviewPath(itemID: "23070", sourcePosition: 14), "/library/parts/401/indexes/sd/14000")
        XCTAssertNil(unindexed.indexedPreviewPath(itemID: "23070", sourcePosition: 34.021))
        let duplicates = try media(metadata.replacingOccurrences(of: #""id":31043"#, with: #""id":31042"#))
        XCTAssertNil(duplicates.indexedPreviewPath(itemID: "23070", sourcePosition: 14))
        let arbitrary = try media(metadata.replacingOccurrences(of: "/library/parts/402/b.mkv", with: "https://elsewhere.example/library/parts/402/b.mkv"))
        XCTAssertNil(arbitrary.indexedPreviewPath(itemID: "23070", sourcePosition: 14))
    }

    func testIndexedPlexPreviewRejectsUnauthorizedAndRedirectedImages() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let inspector = env["MOONFIN_STOCK_PLEX_TIMELINE_INSPECTOR"].flatMap(URL.init(string:)),
              inspector.scheme == "http", inspector.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable preview denial fixture.")
        }
        for path in ["fixture/redirect", "fixture/unauthorized"] {
            var request = URLRequest(url: inspector.appending(path: path))
            PlexLinkClient.configure(&request, deviceID: "preview-denial-fixture", token: "disposable-sidecar-token")
            let image = await PlaybackNavigationImages.indexedPlex(request)
            XCTAssertNil(image)
        }
        let (receipt, _) = try await URLSession.shared.data(from: inspector.appending(path: "fixture/denied-receipt"))
        let attempts = try JSONDecoder().decode([String: Int].self, from: receipt)
        XCTAssertEqual(attempts["redirectTarget"], 0)
    }

    @MainActor
    func testNativePlayerAdvancesSplitFilesAndReportsOneLogicalSession() async throws {
        let file = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let parts = directory.appending(path: "library/parts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: parts.appending(component: "first.mp4"))
        try FileManager.default.copyItem(at: file, to: parts.appending(component: "second.mp4"))
        let log = TimelineLog()
        let fixture = Self.payload(partDuration: 18_000)
        let request = Self.playbackRequest(directory, resume: 17.6)
        let makeServer: (PlaybackRequest, URL) -> PlaybackServer = { request, base in
            PlaybackServer(request: request, baseURL: base, plexTransport: { request in
                let url = try XCTUnwrap(request.url)
                if url.path.hasSuffix("/:/timeline") {
                    await log.record(Self.parameters(url))
                    return Data()
                }
                XCTAssertTrue(url.path.hasSuffix("/library/metadata/23070"))
                return fixture
            })
        }
        let playback = NativePlayerSession(request: request, serverFactory: makeServer)
        defer { playback.stop() }
        await playback.start()
        XCTAssertGreaterThanOrEqual(playback.navigationPosition, 17.55)
        let clock = ContinuousClock()
        let transitionDeadline = clock.now + .seconds(8)
        while clock.now < transitionDeadline, playback.navigationPosition < 18.2, playback.prompt == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(playback.prompt)
        XCTAssertEqual((playback.player.currentItem?.asset as? AVURLAsset)?.url.lastPathComponent, "second.mp4")
        XCTAssertGreaterThanOrEqual(playback.navigationPosition, 18.2)
        XCTAssertFalse(playback.isFinished, "The first file must not finish the logical movie.")
        playback.stop()
        let stopDeadline = clock.now + .seconds(3)
        while clock.now < stopDeadline, await log.events.last?["state"] != "stopped" {
            try await Task.sleep(for: .milliseconds(50))
        }
        let events = await log.events
        XCTAssertEqual(events.first?["state"], "playing")
        XCTAssertEqual(events.filter { $0["state"] == "stopped" }.count, 1)
        XCTAssertEqual(Set(events.compactMap { $0["X-Plex-Session-Identifier"] }).count, 1)
        XCTAssertEqual(Set(events.compactMap { $0["ratingKey"] }), ["23070"])
        XCTAssertEqual(Set(events.compactMap { $0["duration"] }), ["36000"])
        let finalTime = try XCTUnwrap(events.last?["time"].flatMap(Int.init))
        XCTAssertGreaterThanOrEqual(finalTime, 18_200)

        let resumed = NativePlayerSession(request: Self.playbackRequest(directory, resume: 20), serverFactory: makeServer)
        defer { resumed.stop() }
        await resumed.start()
        XCTAssertEqual((resumed.player.currentItem?.asset as? AVURLAsset)?.url.lastPathComponent, "second.mp4")
        XCTAssertEqual(resumed.player.currentTime().seconds, 2, accuracy: 0.4)
        XCTAssertEqual(resumed.navigationPosition, 20, accuracy: 0.4)
    }

    func testPremiereFindsUniqueEmbeddedTextAcrossSplitOriginalsWithoutRequiringAudio() throws {
        func choices(_ data: Data) throws -> MediaItem.Source {
            let movie = try XCTUnwrap(PlexCatalog.decodePage(data, endpoint: .detail("23070")).items.first)
            return try XCTUnwrap(movie.mediaSources?.first { $0.id == "31042" })
        }
        let source = try choices(Self.embeddedPremierePayload(hasAudio: false))
        XCTAssertNil(source.plexPreplayAudio)
        let captions = try XCTUnwrap(source.plexPreplayCaptions, "The exact split edition should expose its common local captions.")
        XCTAssertTrue(captions.offersOff)
        XCTAssertEqual(captions.partID, 401)
        XCTAssertEqual(captions.choices.map(\.id), [31, 32, 33])
        XCTAssertEqual(captions.choices.map { $0.embeddedIdentity?.language }, ["en", "fr", "fr"])
        XCTAssertEqual(captions.choices.map { $0.embeddedIdentity?.isForced }, [false, false, true])
        let ambiguous = try choices(Self.embeddedPremierePayload(ambiguousFrench: true))
        XCTAssertEqual(ambiguous.plexPreplayCaptions?.choices.map(\.id), [31, 33])
        let incompatible = try choices(Self.embeddedPremierePayload(secondPath: "/library/parts/402/second.mkv"))
        XCTAssertNil(incompatible.plexPreplayCaptions)
    }

    func testPremiereSplitCaptionResolvesEachLocalTrackAndKeepsOptionalExplicitAudio() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        for selectAudio in [false, true] {
            let metadata = Self.embeddedPremierePayload(hasAudio: selectAudio)
            let fixture = PremiereStackMetadata(metadata)
            let request = try Self.embeddedPremiereRequest(base, metadata: metadata, selectAudio: selectAudio)
            let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            let resumed = try await server.resolve()
            XCTAssertEqual(resumed.method, "DirectPlay")
            XCTAssertEqual(resumed.plexPart?.id, 402)
            XCTAssertEqual(resumed.partOffset, 20)
            XCTAssertEqual(resumed.preferredPlexEmbeddedSubtitle?.id, 41)
            XCTAssertEqual(resumed.preferredPlexAudio?.id, selectAudio ? 21 : nil)
            XCTAssertTrue(resumed.usesPlexPreplaySubtitle)
            let first = try await server.resolvePart(0, of: resumed)
            XCTAssertEqual(first.preferredPlexEmbeddedSubtitle?.id, 32)
            XCTAssertEqual(first.preferredPlexAudio?.id, selectAudio ? 12 : nil)
            XCTAssertEqual(first.sessionID, resumed.sessionID)
            let next = try await server.resolvePart(1, of: first)
            XCTAssertEqual(next.preferredPlexEmbeddedSubtitle?.id, 41)
            XCTAssertEqual(next.preferredPlexAudio?.id, selectAudio ? 21 : nil)
            XCTAssertEqual(next.sessionID, resumed.sessionID)
            let paths = await fixture.calls
            XCTAssertEqual(paths, Array(repeating: "/proxy/library/metadata/23070", count: 3))
        }
    }

    func testPremiereSplitCaptionClearsLocalSubtitlesAndRejectsUnverifiedFilesOrUncappedBurn() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let metadata = Self.embeddedPremierePayload()
        let fixture = PremiereStackMetadata(metadata)
        var off = try Self.embeddedPremiereRequest(base, metadata: metadata, selectAudio: false)
        off.trackSelection?.subtitles = .off
        off.trackSelection?.plexEmbeddedSubtitle = nil
        let offServer = PlaybackServer(request: off, baseURL: base, plexTransport: { try await fixture.send($0) })
        let resumed = try await offServer.resolve()
        XCTAssertTrue(resumed.usesPlexPreplaySubtitle)
        XCTAssertNil(resumed.preferredPlexEmbeddedSubtitle)
        let first = try await offServer.resolvePart(0, of: resumed)
        XCTAssertTrue(first.usesPlexPreplaySubtitle)
        XCTAssertNil(first.preferredPlexEmbeddedSubtitle)

        let captioned = try Self.embeddedPremiereRequest(base, metadata: metadata, selectAudio: true)
        let captionServer = PlaybackServer(request: captioned, baseURL: base, plexTransport: { try await fixture.send($0) })
        let active = try await captionServer.resolve()
        await fixture.replace(with: Self.embeddedPremierePayload(ambiguousFrench: true))
        do {
            _ = try await captionServer.resolvePart(0, of: active)
            XCTFail("The stale text choice must not start another file.")
        } catch let failure as PlaybackFailure {
            XCTAssertTrue(failure.localizedDescription.contains("Automatic subtitles"))
        }
        do {
            _ = try await captionServer.resolve(forceTranscoding: true)
            XCTFail("An uncapped local split-file subtitle choice must not touch the HLS encoder.")
        } catch let failure as PlaybackFailure {
            XCTAssertTrue(failure.localizedDescription.contains("Direct Play"))
        }
        let paths = await fixture.calls
        XCTAssertEqual(paths, Array(repeating: "/proxy/library/metadata/23070", count: 4))
    }

    private static func embeddedPremiereRequest(_ base: URL, metadata: Data, selectAudio: Bool,
                                               resume: Double = 23, accessToken: String = "") throws -> PlaybackRequest {
        let movie = try XCTUnwrap(PlexCatalog.decodePage(metadata, endpoint: .detail("23070")).items.first)
        let source = try XCTUnwrap(movie.mediaSources?.first { $0.id == "31042" })
        let captions = try XCTUnwrap(source.plexPreplayCaptions)
        let chosen = try XCTUnwrap(captions.choices.first { $0.id == 32 })
        var draft = PlaybackTrackSelection()
        draft.changeSource(to: source.id)
        draft.plexPartID = captions.partID
        draft.plexMultipartFiles = captions.files
        draft.plexEmbeddedSubtitle = chosen
        draft.subtitles = .track(chosen.id)
        if selectAudio {
            let audio = try XCTUnwrap(source.plexPreplayAudio?.choices.first { $0.language == "fr" })
            draft.plexAudioChoice = audio
            draft.audioIndex = audio.id
        }
        var request = playbackRequest(base, resume: resume, accessToken: accessToken)
        request.trackSelection = draft
        return request
    }

    #if os(iOS)
    func testUncappedEpisodeNextUpPinsTheFreshAuthorizedSplitOriginals() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let metadata = """
        {"MediaContainer":{"Metadata":[{"ratingKey":"23070","grandparentRatingKey":"11","type":"episode",
          "Media":[{"id":31042,"Part":[{"id":401,"key":"/library/parts/401/first.mp4","duration":20000},
                                        {"id":402,"key":"/library/parts/402/second.mp4","duration":24000}]}]}]}}
        """
        let parts = try [401: "first", 402: "second"].sorted { $0.key < $1.key }.map { id, name in
            try XCTUnwrap(PlexPreplayFile(partID: id, key: "/library/parts/\(id)/\(name).mp4"))
        }
        let split = try XCTUnwrap(PlexSplitEpisode(sourceID: "31042", files: parts))
        let fixture = PremiereStackMetadata(Data(metadata.utf8))
        var playback = Self.playbackRequest(base, resume: 1, accessToken: "split-viewer")
        playback.accountID = "verified-profile"
        playback.isEpisode = true
        playback.episodeContext = PlaybackEpisodeContext(item: MediaItem(id: "23070", name: "Episode", type: "Episode", seriesID: "11"))
        playback.plexSplitEpisode = split
        let original = PlaybackServer(request: playback, baseURL: base, plexTransport: { try await fixture.send($0) })
        let first = try await original.resolve()
        XCTAssertEqual(first.url.path, "/proxy/library/parts/401/first.mp4")
        XCTAssertEqual(first.verifiedDirectSplitEpisode, split)
        let firstSession = try XCTUnwrap(first.sessionID.flatMap(UUID.init(uuidString:)))
        XCTAssertEqual(first.verifiedSplitChild?.session, .direct(firstSession))
        XCTAssertEqual(first.verifiedSplitChild?.rendition, split)
        XCTAssertNil(first.verifiedFinalSplitChild)
        let reached = try await original.resolvePart(1, of: first)
        XCTAssertEqual(reached.sessionID, first.sessionID)
        XCTAssertEqual(reached.url.path, "/proxy/library/parts/402/second.mp4")
        XCTAssertEqual(reached.verifiedFinalSplitChild?.rendition, split)
        XCTAssertNil(reached.encoderSessionID)
        XCTAssertEqual(reached.partOffset, 20)

        playback.resumeTicks = 0
        playback.requiredPlexDirectSplitEpisode = split
        let pinned = PlaybackServer(request: playback, baseURL: base, plexTransport: { try await fixture.send($0) })
        let fresh = try await pinned.resolve()
        XCTAssertEqual(fresh.method, "DirectPlay")
        XCTAssertEqual(fresh.partIndex, 0)
        XCTAssertEqual(fresh.verifiedDirectSplitEpisode, split)
        XCTAssertNil(fresh.preferredPlexAudio)
        XCTAssertNil(fresh.preferredPlexEmbeddedSubtitle)

        let changedFiles = metadata.replacingOccurrences(of: "/402/second.mp4", with: "/402/other.mp4")
        await fixture.replace(with: Data(changedFiles.utf8))
        do {
            _ = try await pinned.resolve()
            XCTFail("A changed original must not be used as a verified successor.")
        } catch is PlaybackFailure {}
        let ordinary = try await original.resolvePart(1, of: first)
        XCTAssertEqual(ordinary.url.path, "/proxy/library/parts/402/second.mp4")
        XCTAssertNil(ordinary.verifiedFinalSplitChild, "The ordinary split can continue but stale metadata cannot authorize Next Up.")
        do {
            _ = try await pinned.resolvePart(1, of: fresh)
            XCTFail("The pinned successor must retain its exact original graph when it reaches file two.")
        } catch is PlaybackFailure {}
        let wrongSeries = metadata.replacingOccurrences(of: #""grandparentRatingKey":"11""#, with: #""grandparentRatingKey":"12""#)
        await fixture.replace(with: Data(wrongSeries.utf8))
        do {
            _ = try await pinned.resolve()
            XCTFail("The same file IDs in a different series cannot verify this successor.")
        } catch is PlaybackFailure {}
        do {
            _ = try await pinned.resolve(forceTranscoding: true)
            XCTFail("This exact Direct Play request must not fall back to an encoder.")
        } catch is PlaybackFailure {}

        let paths = await fixture.calls
        XCTAssertEqual(paths, Array(repeating: "/proxy/library/metadata/23070", count: 7))
    }
    #endif

    func testPremiereDirectAudioReresolvesEachExactPartOnTheOriginalTimeline() async throws {
        let metadata = Self.premierePayload()
        let fixture = PremiereStackMetadata(metadata)
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let request = try Self.premiereRequest(base, resume: 22.5, metadata: metadata)
        let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        let resumed = try await server.resolve()
        XCTAssertEqual(resumed.url.path, "/proxy/library/parts/402/second.mp4")
        XCTAssertEqual(resumed.method, "DirectPlay")
        XCTAssertEqual(resumed.partOffset, 20)
        XCTAssertEqual(resumed.runtime, 44)
        XCTAssertEqual(resumed.preferredPlexAudio?.id, 21)
        XCTAssertEqual(resumed.preferredPlexAudio?.language, "fr")

        let first = try await server.resolvePart(0, of: resumed)
        XCTAssertEqual(first.url.path, "/proxy/library/parts/401/first.mp4")
        XCTAssertEqual(first.preferredPlexAudio?.id, 12)
        XCTAssertEqual(first.sessionID, resumed.sessionID)
        let next = try await server.resolvePart(1, of: first)
        XCTAssertEqual(next.preferredPlexAudio?.id, 21)
        XCTAssertEqual(next.sessionID, resumed.sessionID)
        let calls = await fixture.calls
        XCTAssertEqual(calls, Array(repeating: "/proxy/library/metadata/23070", count: 3))
    }

    func testPremiereDirectAudioRefusesChangedPartsAndAnUnexpectedEncoder() async throws {
        let metadata = Self.premierePayload()
        let fixture = PremiereStackMetadata(metadata)
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let request = try Self.premiereRequest(base, resume: 1, metadata: metadata)
        let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        let first = try await server.resolve()
        let durationDrift = Data(String(decoding: metadata, as: UTF8.self)
            .replacingOccurrences(of: #""duration":20000"#, with: #""duration":21000"#).utf8)
        for changed in [Self.premierePayload(secondPath: "/library/parts/402/replaced.mp4"),
                        Self.premierePayload(duplicateFrench: true), durationDrift] {
            await fixture.replace(with: changed)
            do {
                _ = try await server.resolvePart(1, of: first)
                XCTFail("A changed split file must leave the active original alone.")
            } catch let failure as PlaybackFailure {
                XCTAssertTrue(failure.localizedDescription.contains("Automatic audio")
                                  || failure.localizedDescription.contains("choose tracks again"))
            }
        }
        do {
            _ = try await server.resolve(forceTranscoding: true)
            XCTFail("An explicit split audio choice must not prepare HLS.")
        } catch is PlaybackFailure { }
        let paths = await fixture.calls
        XCTAssertEqual(paths, Array(repeating: "/proxy/library/metadata/23070", count: 4))
    }

    func testPremiereCappedSplitHLSWritesOnlyTheReachedFileAndPreservesItsSavedCaption() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        for resume in [22.5, 1.0] {
            let fixture = SplitEncoderFixture(resume == 1 ? .lostReceipt : .applied)
            var request = try Self.premiereRequest(base, resume: resume, metadata: Self.premierePayload())
            request.maxStreamingBitrate = 8_000_000
            let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            let stream: PlaybackServer.Stream
            do {
                stream = try await server.resolve()
            } catch {
                return XCTFail("The capped Plex file could not start: \(error.localizedDescription)")
            }
            let startsInSecond = resume > 20
            let index = startsInSecond ? 1 : 0
            let partID = startsInSecond ? 402 : 401
            XCTAssertEqual(stream.method, "Transcode")
            XCTAssertEqual(stream.partIndex, index)
            XCTAssertEqual(stream.plexPart?.id, partID)
            XCTAssertEqual(stream.partOffset, startsInSecond ? 20 : 0)
            XCTAssertEqual(stream.selectedBurnedSubtitleID, startsInSecond ? 32 : 31)
            XCTAssertNil(stream.preferredPlexAudio)
            let parameters = Self.parameters(stream.url)
            XCTAssertEqual(parameters["partIndex"], String(index))
            XCTAssertEqual(parameters["subtitles"], "burn")
            XCTAssertEqual(parameters["maxVideoBitrate"], "8000")
            let afterStart = await fixture.savedAudio
            XCTAssertEqual(afterStart, startsInSecond ? [401: 11, 402: 21] : [401: 12, 402: 22])
            let firstCalls = await fixture.calls
            XCTAssertEqual(firstCalls.map(\.method), ["GET", "PUT", "GET", "GET"])
            XCTAssertEqual(firstCalls[1].path, "/proxy/library/parts/\(partID)")
            XCTAssertEqual(firstCalls[1].query, ["audioStreamID": startsInSecond ? "21" : "12", "allParts": "0"])
            XCTAssertEqual(firstCalls.last?.query["session"], parameters["session"])

            if !startsInSecond {
                let second = try await server.resolvePart(1, of: stream)
                XCTAssertEqual(second.partOffset, 20)
                XCTAssertEqual(second.runtime, 44)
                XCTAssertEqual(second.selectedBurnedSubtitleID, 32)
                XCTAssertEqual(second.sessionID, stream.sessionID)
                XCTAssertNotEqual(second.encoderSessionID, stream.encoderSessionID)
                let calls = await fixture.calls
                let updates = calls.filter { $0.method == "PUT" }
                XCTAssertEqual(updates.map(\.path), ["/proxy/library/parts/401", "/proxy/library/parts/402"])
                XCTAssertEqual(updates.last?.query, ["audioStreamID": "21", "allParts": "0"])
            }
            let captions = await fixture.savedCaptions
            XCTAssertEqual(captions, [401: 31, 402: 32])
        }
    }

    func testPremiereCappedSplitHLSRefusesChangedPreferencesOrUnverifiedEncoderIdentity() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        for mode in [SplitEncoderFixture.Mode.captionDrift, .unrelatedAudioDrift, .wrongActiveFile,
                     .missingTitleIdentity, .missingVersionIdentity] {
            let fixture = SplitEncoderFixture(mode)
            var request = try Self.premiereRequest(base, resume: 22.5, metadata: Self.premierePayload())
            request.maxStreamingBitrate = 8_000_000
            let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            do {
                _ = try await server.resolve()
                XCTFail("Plex must verify the exact active file, title, version and retained caption for \(mode).")
            } catch is PlaybackFailure { }
            let calls = await fixture.calls
            XCTAssertEqual(calls.filter { $0.method == "PUT" }.count, 1)
            let decision = calls.filter { $0.path.hasSuffix("/decision") }
            let stop = calls.filter { $0.path.hasSuffix("/stop") }
            let changedPreferences = mode == .captionDrift || mode == .unrelatedAudioDrift
            XCTAssertEqual(decision.count, changedPreferences ? 0 : 1)
            XCTAssertEqual(stop.count, decision.count)
            XCTAssertEqual(stop.first?.query["session"], decision.first?.query["session"])
        }
    }

    func testPremiereCappedSplitHLSBurnsTheReachedTextCaptionAndRetainsSavedAudio() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        for resume in [23.0, 1.0] {
            let first = resume < 20
            let fixture = SplitEncoderFixture(first ? .lostReceipt : .applied, selectedText: true)
            var request = try Self.embeddedPremiereRequest(base, metadata: Self.embeddedPremierePayload(),
                                                         selectAudio: false, resume: resume)
            request.maxStreamingBitrate = 8_000_000
            let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            let stream = try await server.resolve()
            XCTAssertEqual(stream.method, "Transcode")
            XCTAssertEqual(stream.plexPart?.id, first ? 401 : 402)
            XCTAssertEqual(stream.partOffset, first ? 0 : 20)
            XCTAssertEqual(stream.selectedBurnedSubtitleID, first ? 32 : 41)
            XCTAssertFalse(stream.usesPlexPreplaySubtitle)
            XCTAssertNil(stream.preferredPlexEmbeddedSubtitle)
            XCTAssertNil(stream.preferredPlexAudio)
            let beforeRollover = await fixture.savedCaptions
            XCTAssertEqual(beforeRollover, first ? [401: 32, 402: 42] : [401: 31, 402: 41])
            let start = await fixture.calls
            XCTAssertEqual(start.map(\.method), ["GET", "PUT", "GET", "GET"])
            XCTAssertEqual(start[1].path, first ? "/proxy/library/parts/401" : "/proxy/library/parts/402")
            XCTAssertEqual(start[1].query, ["subtitleStreamID": first ? "32" : "41", "allParts": "0"])
            XCTAssertEqual(start[3].query["session"], Self.parameters(stream.url)["session"])
            if first {
                let rollover = try await server.resolvePart(1, of: stream)
                XCTAssertEqual(rollover.sessionID, stream.sessionID)
                XCTAssertNotEqual(rollover.encoderSessionID, stream.encoderSessionID)
                XCTAssertEqual(rollover.partOffset, 20)
                XCTAssertEqual(rollover.runtime, 44)
                XCTAssertEqual(rollover.selectedBurnedSubtitleID, 41)
                let writes = await fixture.calls.filter { $0.method == "PUT" }
                XCTAssertEqual(writes.map(\.path), ["/proxy/library/parts/401", "/proxy/library/parts/402"])
                XCTAssertEqual(writes.last?.query, ["subtitleStreamID": "41", "allParts": "0"])
            }
            let savedAudio = await fixture.savedAudio
            XCTAssertEqual(savedAudio, [401: 11, 402: 22])
        }
    }

    func testPremiereCappedSplitHLSAppliesExplicitAudioAndTextInOneExactFileUpdate() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let fixture = SplitEncoderFixture(.applied, selectedText: true, explicitAudio: true)
        var request = try Self.embeddedPremiereRequest(base, metadata: Self.embeddedPremierePayload(), selectAudio: true)
        request.maxStreamingBitrate = 8_000_000
        let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        let stream = try await server.resolve()
        XCTAssertEqual(stream.selectedBurnedSubtitleID, 41)
        let start = await fixture.calls
        XCTAssertEqual(start.filter { $0.method == "PUT" }.map(\.query),
                       [["allParts": "0", "audioStreamID": "21", "subtitleStreamID": "41"]])
        let audio = await fixture.savedAudio
        XCTAssertEqual(audio, [401: 11, 402: 21])
        let another = try await server.resolve()
        XCTAssertEqual(another.selectedBurnedSubtitleID, 41)
        let allCalls = await fixture.calls
        XCTAssertEqual(allCalls.filter { $0.method == "PUT" }.count, 1)
    }

    func testPremiereCappedSplitHLSRefusesAudioDriftOrAnUnverifiedBurnedTextDecision() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        for mode in [SplitEncoderFixture.Mode.selectedAudioDrift, .unrelatedAudioDrift, .wrongDecisionAudio,
                     .wrongDecisionCaption, .decisionCopiesVideo, .missingTitleIdentity, .wrongActiveFile] {
            let fixture = SplitEncoderFixture(mode, selectedText: true)
            var request = try Self.embeddedPremiereRequest(base, metadata: Self.embeddedPremierePayload(), selectAudio: false)
            request.maxStreamingBitrate = 8_000_000
            let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            do {
                _ = try await server.resolve()
                XCTFail("Plex must verify the exact burned text and retained audio for \(mode).")
            } catch is PlaybackFailure { }
            let calls = await fixture.calls
            XCTAssertEqual(calls.filter { $0.method == "PUT" }.count, 1)
            let decision = calls.filter { $0.path.hasSuffix("/decision") }
            let stop = calls.filter { $0.path.hasSuffix("/stop") }
            let changedPreferences = mode == .selectedAudioDrift || mode == .unrelatedAudioDrift
            XCTAssertEqual(decision.count, changedPreferences ? 0 : 1)
            XCTAssertEqual(stop.count, decision.count)
            XCTAssertEqual(stop.first?.query["session"], decision.first?.query["session"])
        }
    }

    func testPremiereOffersSharedSubRipChoicesAcrossMKVFilesAsServerRenderedOnly() throws {
        func captions(_ metadata: Data) throws -> PlexPreplayCaptions? {
            let movie = try XCTUnwrap(PlexCatalog.decodePage(metadata, endpoint: .detail("23070")).items.first)
            return movie.mediaSources?.first { $0.id == "31042" }?.plexPreplayCaptions
        }
        let tracks = try XCTUnwrap(captions(Self.subRipPremierePayload()))
        XCTAssertFalse(tracks.offersOff)
        XCTAssertFalse(tracks.offersOff(withStreamingBitrate: 0))
        XCTAssertTrue(tracks.offersOff(withStreamingBitrate: 8_000_000))
        XCTAssertTrue(PlexPreplayCaptions(partID: tracks.partID, choices: tracks.choices).offersOff)
        XCTAssertEqual(tracks.partID, 401)
        let subRip = tracks.choices.filter { $0.rendering == .serverRendered(.subRip) }
        XCTAssertEqual(subRip.map(\.id), [31, 32, 33])
        XCTAssertEqual(tracks.choices.filter { $0.rendering == .serverRendered(.pgs) }.map(\.id), [34])
        XCTAssertTrue(tracks.choices.allSatisfy { $0.requiresTranscoding && $0.embeddedIdentity == nil })
        let ambiguous = try captions(Self.subRipPremierePayload(ambiguousFrench: true))
        XCTAssertEqual(ambiguous?.choices.filter { $0.rendering == .serverRendered(.subRip) }.map(\.id), [31, 33])
        XCTAssertNil(try captions(Self.subRipPremierePayload(mixedFormat: true)))
    }

    @MainActor
    func testPremiereSplitSubRipWithoutCapRequiresPlexLimitBeforeNetworkOrFallback() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let fixture = SplitEncoderFixture(.applied, selectedText: true, subRip: true)
        var request = Self.playbackRequest(base, resume: 23)
        var draft = PlaybackTrackSelection()
        draft.changeSource(to: "31042")
        draft.plexPartID = 401
        draft.plexMultipartFiles = try [XCTUnwrap(PlexPreplayFile(partID: 401, key: "/library/parts/401/first.mkv")),
                                       XCTUnwrap(PlexPreplayFile(partID: 402, key: "/library/parts/402/second.mkv"))]
        draft.subtitles = .track(32)
        draft.plexEmbeddedSubtitle = .init(id: 32, title: "First French", rendering: .serverRendered(.subRip))
        request.trackSelection = draft
        let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        for force in [false, true] {
            do {
                _ = try await server.resolve(forceTranscoding: force)
                XCTFail("SubRip requires a verified configured Plex HLS cap.")
            } catch let failure as PlaybackFailure {
                XCTAssertTrue(failure.localizedDescription.contains("Plex streaming quality limit"))
            }
        }
        let player = NativePlayerSession(request: request, startsPaused: true, serverFactory: { _, _ in server })
        await player.start()
        defer { player.stop() }
        guard case .playback(let message, let canTranscode) = player.prompt else {
            return XCTFail("Expected a recoverable streaming quality prompt.")
        }
        XCTAssertTrue(message.contains("Plex streaming quality limit"))
        XCTAssertFalse(canTranscode)
        XCTAssertNil(player.player.currentItem)
        let calls = await fixture.calls
        XCTAssertTrue(calls.isEmpty)
    }

    func testPremiereCappedSplitSubRipPreservesSavedAudioAndResolvesTheSubtitlePerReachedFile() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let metadata = Self.subRipPremierePayload()
        for resume in [22.5, 17.5] {
            let caseResumesInSecond = resume > 20
            let fixture = SplitEncoderFixture(.lostReceipt, selectedText: true, subRip: true)
            var request = try Self.embeddedPremiereRequest(base, metadata: metadata, selectAudio: false, resume: resume)
            request.maxStreamingBitrate = 8_000_000
            let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            let stream = try await server.resolve()
            XCTAssertEqual(stream.method, "Transcode")
            XCTAssertEqual(stream.selectedBurnedSubtitleID, caseResumesInSecond ? 41 : 32)
            XCTAssertEqual(stream.partOffset, caseResumesInSecond ? 20 : 0)
            XCTAssertNil(stream.preferredPlexEmbeddedSubtitle)
            XCTAssertFalse(stream.usesPlexPreplaySubtitle)
            let updated = await fixture.savedCaptions
            XCTAssertEqual(updated, caseResumesInSecond ? [401: 31, 402: 41] : [401: 32, 402: 42])
            if !caseResumesInSecond {
                let next = try await server.resolvePart(1, of: stream)
                XCTAssertEqual(next.sessionID, stream.sessionID)
                XCTAssertNotEqual(next.encoderSessionID, stream.encoderSessionID)
                XCTAssertEqual(next.selectedBurnedSubtitleID, 41)
                XCTAssertEqual(next.partOffset, 20)
                XCTAssertEqual(next.runtime, 44)
            }
            let calls = await fixture.calls
            let updates = calls.filter { $0.method == "PUT" }
            XCTAssertEqual(updates.map(\.path), caseResumesInSecond ? ["/proxy/library/parts/402"]
                           : ["/proxy/library/parts/401", "/proxy/library/parts/402"])
            XCTAssertEqual(updates.map(\.query), caseResumesInSecond ? [["subtitleStreamID": "41", "allParts": "0"]]
                           : [["subtitleStreamID": "32", "allParts": "0"], ["subtitleStreamID": "41", "allParts": "0"]])
            let audio = await fixture.savedAudio
            XCTAssertEqual(audio, [401: 11, 402: 22])
        }
    }

    func testPremiereCappedSplitHLSOffClearsOnlyEachReachedFilesCaptionAndKeepsItsAudio() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        for subRip in [false, true] {
            for resume in [22.5, 17.5] {
                let startsInSecond = resume > 20
                let fixture = SplitEncoderFixture(.lostReceipt, selectedText: true, subRip: subRip, turnsOff: true)
                let request = try Self.splitOffRequest(base, subRip: subRip, resume: resume)
                let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
                let stream = try await server.resolve()
                XCTAssertEqual(stream.method, "Transcode")
                XCTAssertEqual(stream.partOffset, startsInSecond ? 20 : 0)
                XCTAssertEqual(stream.plexPart?.id, startsInSecond ? 402 : 401)
                XCTAssertEqual(Self.parameters(stream.url)["subtitles"], "none")
                XCTAssertNil(stream.selectedBurnedSubtitleID)
                XCTAssertFalse(stream.usesPlexPreplaySubtitle)
                XCTAssertNil(stream.preferredPlexEmbeddedSubtitle)
                let beforeRollover = await fixture.savedCaptions
                XCTAssertEqual(beforeRollover, startsInSecond ? [401: 31, 402: 0] : [401: 0, 402: 42])
                let start = await fixture.calls
                XCTAssertEqual(start.map(\.method), ["GET", "PUT", "GET", "GET"])
                XCTAssertEqual(start[1].path, startsInSecond ? "/proxy/library/parts/402" : "/proxy/library/parts/401")
                XCTAssertEqual(start[1].query, ["subtitleStreamID": "0", "allParts": "0"])
                XCTAssertEqual(start[3].query["session"], Self.parameters(stream.url)["session"])
                if !startsInSecond {
                    let next = try await server.resolvePart(1, of: stream)
                    XCTAssertEqual(next.sessionID, stream.sessionID)
                    XCTAssertNotEqual(next.encoderSessionID, stream.encoderSessionID)
                    XCTAssertEqual(next.partOffset, 20)
                    XCTAssertEqual(next.runtime, 44)
                    XCTAssertNil(next.selectedBurnedSubtitleID)
                    let writes = await fixture.calls.filter { $0.method == "PUT" }
                    XCTAssertEqual(writes.map(\.path), ["/proxy/library/parts/401", "/proxy/library/parts/402"])
                    XCTAssertEqual(writes.last?.query, ["subtitleStreamID": "0", "allParts": "0"])
                }
                let again = try await server.resolve()
                XCTAssertNil(again.selectedBurnedSubtitleID)
                let writes = await fixture.calls.filter { $0.method == "PUT" }
                XCTAssertEqual(writes.count, startsInSecond ? 1 : 2, "Confirmed Off must not write on replay.")
                let savedAudio = await fixture.savedAudio
                XCTAssertEqual(savedAudio, [401: 11, 402: 22])
            }
        }
    }

    func testPremiereCappedSplitHLSOffRejectsUnrelatedPreferenceChangesAndWrongEncoderOutput() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        for mode in [SplitEncoderFixture.Mode.ignoresSubtitleOff, .unrelatedCaptionDrift, .selectedAudioDrift,
                     .wrongDecisionAudio, .wrongDecisionCaption, .wrongDecisionSubtitleDelivery,
                     .missingVersionIdentity, .wrongActiveFile] {
            let fixture = SplitEncoderFixture(mode, selectedText: true, subRip: true, turnsOff: true)
            let request = try Self.splitOffRequest(base, subRip: true, resume: 22.5)
            let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            do {
                _ = try await server.resolve()
                XCTFail("Plex must prove cleared captions, retained audio and the current encoder for \(mode).")
            } catch is PlaybackFailure { }
            let calls = await fixture.calls
            XCTAssertEqual(calls.filter { $0.method == "PUT" }.count, 1)
            let decision = calls.filter { $0.path.hasSuffix("/decision") }
            let stop = calls.filter { $0.path.hasSuffix("/stop") }
            let badReadback = mode == .ignoresSubtitleOff || mode == .unrelatedCaptionDrift || mode == .selectedAudioDrift
            XCTAssertEqual(decision.count, badReadback ? 0 : 1)
            XCTAssertEqual(stop.count, decision.count)
            XCTAssertEqual(stop.first?.query["session"], decision.first?.query["session"])
        }
    }

    func testPremiereCappedSplitHLSOffAndExplicitMP4AudioUseOneReachedFileUpdate() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let fixture = SplitEncoderFixture(.applied, selectedText: true, explicitAudio: true, turnsOff: true)
        let request = try Self.splitOffRequest(base, subRip: false, resume: 22.5, chooseAudio: true)
        let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        let stream = try await server.resolve()
        XCTAssertNil(stream.selectedBurnedSubtitleID)
        let calls = await fixture.calls
        XCTAssertEqual(calls.filter { $0.method == "PUT" }.map(\.query),
                       [["allParts": "0", "audioStreamID": "21", "subtitleStreamID": "0"]])
        let savedAudio = await fixture.savedAudio
        let savedCaptions = await fixture.savedCaptions
        XCTAssertEqual(savedAudio, [401: 11, 402: 21])
        XCTAssertEqual(savedCaptions, [401: 31, 402: 0])
    }

    func testPremiereSplitMKVOffWithoutCapRequiresPlexStreamingBeforeOpeningAnOriginal() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let fixture = SplitEncoderFixture(.applied, selectedText: true, subRip: true, turnsOff: true)
        var request = try Self.splitOffRequest(base, subRip: true, resume: 22.5)
        request.maxStreamingBitrate = nil
        let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        for force in [false, true] {
            do {
                _ = try await server.resolve(forceTranscoding: force)
                XCTFail("MKV Off is only scoped to verified capped HLS.")
            } catch let failure as PlaybackFailure {
                XCTAssertTrue(failure.localizedDescription.contains("Plex streaming quality limit"))
            }
        }
        let calls = await fixture.calls
        XCTAssertTrue(calls.isEmpty)
    }

    private static func splitOffRequest(_ base: URL, subRip: Bool, resume: Double, chooseAudio: Bool = false) throws -> PlaybackRequest {
        let metadata = subRip ? Self.subRipPremierePayload() : Self.embeddedPremierePayload()
        var request = try Self.embeddedPremiereRequest(base, metadata: metadata, selectAudio: chooseAudio, resume: resume)
        request.trackSelection?.subtitles = .off
        request.trackSelection?.plexEmbeddedSubtitle = nil
        request.maxStreamingBitrate = 8_000_000
        return request
    }

    func testPremiereListsOnlyUniquePGSChoicesInEveryMKVAndNeverMatchesSubRipToPGS() throws {
        func captions(_ metadata: Data) throws -> PlexPreplayCaptions? {
            let movie = try XCTUnwrap(PlexCatalog.decodePage(metadata, endpoint: .detail("23070")).items.first)
            return movie.mediaSources?.first { $0.id == "31042" }?.plexPreplayCaptions
        }
        let tracks = try XCTUnwrap(captions(Self.pgsPremierePayload()))
        XCTAssertEqual(tracks.choices.map(\.id), [31, 32, 33])
        XCTAssertTrue(tracks.choices.allSatisfy {
            $0.requiresTranscoding && $0.rendering == .serverRendered(.pgs) && $0.embeddedIdentity == nil
        })
        XCTAssertEqual(tracks.choices.compactMap { $0.splitIdentity?.language }, ["en", "fr", "fr"])
        XCTAssertEqual(tracks.choices.compactMap { $0.splitIdentity?.isForced }, [false, false, true])
        XCTAssertEqual(try captions(Self.pgsPremierePayload(ambiguousFrench: true))?.choices.map(\.id), [31, 33])
        XCTAssertNil(try captions(Self.pgsPremierePayload(mixedSubRip: true)))
        XCTAssertFalse(tracks.offersOff(withStreamingBitrate: 0))
        XCTAssertTrue(tracks.offersOff(withStreamingBitrate: 8_000_000))
    }

    func testPremiereCappedSplitPGSBurnsEachReachedFilesBitmapAndPreservesSavedAudio() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let metadata = Self.pgsPremierePayload()
        for resume in [22.5, 17.5] {
            let startsInSecondFile = resume > 20
            let fixture = SplitEncoderFixture(.lostReceipt, selectedText: true, subRip: true, pgs: true)
            var request = try Self.embeddedPremiereRequest(base, metadata: metadata, selectAudio: false, resume: resume)
            request.maxStreamingBitrate = 8_000_000
            XCTAssertEqual(request.trackSelection?.plexEmbeddedSubtitle?.rendering, .serverRendered(.pgs))
            let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            let stream = try await server.resolve()
            XCTAssertEqual(stream.method, "Transcode")
            XCTAssertEqual(stream.selectedBurnedSubtitleID, startsInSecondFile ? 41 : 32)
            XCTAssertEqual(stream.partOffset, startsInSecondFile ? 20 : 0)
            XCTAssertNil(stream.preferredPlexEmbeddedSubtitle)
            XCTAssertFalse(stream.usesPlexPreplaySubtitle)
            let captions = await fixture.savedCaptions
            XCTAssertEqual(captions, startsInSecondFile ? [401: 31, 402: 41] : [401: 32, 402: 42])
            if !startsInSecondFile {
                let next = try await server.resolvePart(1, of: stream)
                XCTAssertEqual(next.sessionID, stream.sessionID)
                XCTAssertNotEqual(next.encoderSessionID, stream.encoderSessionID)
                XCTAssertEqual(next.selectedBurnedSubtitleID, 41)
                XCTAssertEqual(next.partOffset, 20)
                XCTAssertEqual(next.runtime, 44)
            }
            let calls = await fixture.calls
            let updates = calls.filter { $0.method == "PUT" }
            XCTAssertEqual(updates.map(\.path), startsInSecondFile ? ["/proxy/library/parts/402"]
                           : ["/proxy/library/parts/401", "/proxy/library/parts/402"])
            XCTAssertEqual(updates.map(\.query), startsInSecondFile ? [["subtitleStreamID": "41", "allParts": "0"]]
                           : [["subtitleStreamID": "32", "allParts": "0"], ["subtitleStreamID": "41", "allParts": "0"]])
            let audio = await fixture.savedAudio
            XCTAssertEqual(audio, [401: 11, 402: 22])
        }
    }

    func testPremiereSplitPGSRejectsUncappedChoicesAndAWrongBitmapEncoder() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let fixture = SplitEncoderFixture(.wrongDecisionCaption, selectedText: true, subRip: true, pgs: true)
        var request = try Self.embeddedPremiereRequest(base, metadata: Self.pgsPremierePayload(), selectAudio: false)
        let uncapped = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        for force in [false, true] {
            do {
                _ = try await uncapped.resolve(forceTranscoding: force)
                XCTFail("The split PGS choice needs capped Plex HLS.")
            } catch let failure as PlaybackFailure {
                XCTAssertTrue(failure.localizedDescription.contains("Plex streaming quality limit"))
            }
        }
        let preflight = await fixture.calls
        XCTAssertTrue(preflight.isEmpty)
        request.maxStreamingBitrate = 8_000_000
        let capped = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        do {
            _ = try await capped.resolve()
            XCTFail("The active encoder claimed a different bitmap than the verified PGS choice.")
        } catch is PlaybackFailure { }
        let calls = await fixture.calls
        XCTAssertEqual(calls.filter { $0.method == "PUT" }.count, 1)
        let decision = calls.filter { $0.path.hasSuffix("/decision") }
        let stopped = calls.filter { $0.path.hasSuffix("/stop") }
        XCTAssertEqual(decision.count, 1)
        XCTAssertEqual(stopped.count, 1)
        XCTAssertEqual(stopped.first?.query["session"], decision.first?.query["session"])
    }

    func testPremiereDirectSplitSidecarsOfferOnlyUniqueVerifiedSubRipAcrossBothOriginals() throws {
        func captions(_ metadata: Data) throws -> PlexPreplayCaptions? {
            let movie = try XCTUnwrap(PlexCatalog.decodePage(metadata, endpoint: .detail("23070")).items.first)
            return movie.mediaSources?.first { $0.id == "31042" }?.plexPreplayCaptions
        }
        let offered = try XCTUnwrap(captions(Self.sidecarPremierePayload()))
        XCTAssertEqual(offered.choices.map(\.id), [31, 32, 33])
        XCTAssertEqual(offered.choices.compactMap { $0.splitIdentity?.language }, ["en", "fr", "fr"])
        XCTAssertEqual(offered.choices.compactMap { $0.splitIdentity?.isForced }, [false, false, true])
        XCTAssertTrue(offered.choices.allSatisfy { !$0.isEmbedded && !$0.requiresTranscoding })
        XCTAssertTrue(offered.offersOff)
        XCTAssertEqual(try captions(Self.sidecarPremierePayload(ambiguousFrench: true))?.choices.map(\.id), [31, 33])
        for path in ["https://elsewhere.example/library/streams/41", "/library/streams/999",
                     "/library/streams/%2e%2e/41", "/library/streams/41?anything=unexpected"] {
            XCTAssertEqual(try captions(Self.sidecarPremierePayload(secondFrenchPath: path))?.choices.map(\.id), [31, 33])
        }
        XCTAssertEqual(try captions(Self.sidecarPremierePayload(secondCodec: "webvtt"))?.choices.map(\.id), [31, 33])
        XCTAssertNil(try captions(Self.sidecarPremierePayload(secondFile: "/library/parts/402/second.mkv")))
    }

    func testPremiereDirectSplitSRTDoesNotMaskNativeTextInTheSameLanguage() throws {
        let data = Self.embeddedPremierePayload(matchingSidecars: true)
        let movie = try XCTUnwrap(PlexCatalog.decodePage(data, endpoint: .detail("23070")).items.first)
        let captions = try XCTUnwrap(movie.mediaSources?.first { $0.id == "31042" }?.plexPreplayCaptions)
        XCTAssertEqual(captions.choices.filter { $0.embeddedIdentity?.language == "fr" }.map(\.id), [32, 33])
        XCTAssertEqual(captions.choices.filter { !$0.isEmbedded }.map(\.id), [35])
    }

    func testPremiereDirectSplitSidecarUsesEachExactAuthenticatedPartAndItsSourceTime() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        for chooseAudio in [false, true] {
            let metadata = Self.sidecarPremierePayload()
            let request = try Self.sidecarPremiereRequest(base, metadata: metadata, chooseAudio: chooseAudio)
            let fixture = SplitSidecarFixture(metadata)
            let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            let loader = PlexSubtitleClient(baseURL: base, deviceID: "fixture", token: "split-sidecar-test-token",
                                            transport: { try await fixture.send($0) })
            let resumed = try await server.resolve()
            XCTAssertEqual(resumed.method, "DirectPlay")
            XCTAssertEqual(resumed.plexPart?.id, 402)
            XCTAssertEqual(resumed.partOffset, 20)
            XCTAssertEqual(resumed.preferredPlexAudio?.id, chooseAudio ? 21 : nil)
            let second = try XCTUnwrap(resumed.externalSubtitles.first { $0.id == resumed.preferredExternalSubtitle })
            XCTAssertEqual(second.id, 7)
            let secondSource = try XCTUnwrap(second.plexSource)
            XCTAssertEqual(secondSource.path, "/library/streams/41")
            let secondCues = try await loader.load(secondSource, partOffset: resumed.partOffset)
            XCTAssertNil(secondCues.text(at: 20.9))
            XCTAssertEqual(secondCues.text(at: 21.5), "Second French")
            let first = try await server.resolvePart(0, of: resumed)
            XCTAssertEqual(first.preferredPlexAudio?.id, chooseAudio ? 12 : nil)
            let firstTrack = try XCTUnwrap(first.externalSubtitles.first { $0.id == first.preferredExternalSubtitle })
            XCTAssertEqual(firstTrack.id, second.id, "Equal player indices still resolve different stream IDs.")
            let firstSource = try XCTUnwrap(firstTrack.plexSource)
            XCTAssertEqual(firstSource.path, "/library/streams/32")
            let firstCues = try await loader.load(firstSource, partOffset: first.partOffset)
            XCTAssertEqual(firstCues.text(at: 1.5), "First French")
            let next = try await server.resolvePart(1, of: first)
            XCTAssertEqual(next.sessionID, resumed.sessionID)
            XCTAssertEqual(next.plexPart?.id, 402)
            let calls = await fixture.calls
            XCTAssertEqual(calls, ["/proxy/library/metadata/23070", "/proxy/library/streams/41",
                                   "/proxy/library/metadata/23070", "/proxy/library/streams/32",
                                   "/proxy/library/metadata/23070"])
        }
    }

    func testPremiereSplitSidecarRejectsForcedUncappedPlaybackAndAStaleDirectRoute() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let metadata = Self.sidecarPremierePayload()
        let fixture = SplitSidecarFixture(metadata)
        let request = try Self.sidecarPremiereRequest(base, metadata: metadata, chooseAudio: false)
        let forced = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        do {
            _ = try await forced.resolve(forceTranscoding: true)
            XCTFail("The split sidecar choice should require a configured cap for HLS.")
        } catch let failure as PlaybackFailure {
            XCTAssertTrue(failure.localizedDescription.contains("Plex streaming quality limit"))
        }
        let preflight = await fixture.calls
        XCTAssertTrue(preflight.isEmpty)
        let direct = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        let active = try await direct.resolve(initialTime: 0)
        await fixture.replace(with: Self.sidecarPremierePayload(secondFrenchPath: "/library/streams/999"))
        do {
            _ = try await direct.resolvePart(1, of: active)
            XCTFail("An unverified file-specific sidecar must stop the transition.")
        } catch let failure as PlaybackFailure {
            XCTAssertTrue(failure.localizedDescription.contains("Automatic subtitles"))
        }
        let calls = await fixture.calls
        XCTAssertEqual(calls, ["/proxy/library/metadata/23070", "/proxy/library/metadata/23070"])
    }

    func testPremiereSplitMatroskaSidecarsOfferOnlyVerifiedCappedSRT() throws {
        func captions(_ metadata: Data) throws -> PlexPreplayCaptions? {
            let movie = try XCTUnwrap(PlexCatalog.decodePage(metadata, endpoint: .detail("23070")).items.first)
            return movie.mediaSources?.first { $0.id == "31042" }?.plexPreplayCaptions
        }
        let offered = try XCTUnwrap(captions(Self.cappedSidecarPremierePayload(matroska: true)))
        XCTAssertEqual(offered.choices.map(\.id), [31, 32, 33])
        XCTAssertEqual(offered.choices.compactMap { $0.splitIdentity?.language }, ["en", "fr", "fr"])
        XCTAssertEqual(offered.choices.compactMap { $0.splitIdentity?.isForced }, [false, false, true])
        XCTAssertTrue(offered.choices.allSatisfy { !$0.isEmbedded && $0.requiresTranscoding })
        XCTAssertFalse(offered.offersOff(withStreamingBitrate: 0))
        XCTAssertTrue(offered.offersOff(withStreamingBitrate: 8_000_000))
        let unsafe = Self.cappedSidecarPremierePayload(secondSidecar: "/library/streams/999", matroska: true)
        XCTAssertEqual(try captions(unsafe)?.choices.map(\.id), [31, 33])
        let mixed = String(decoding: Self.cappedSidecarPremierePayload(matroska: true), as: UTF8.self)
            .replacingOccurrences(of: "/library/parts/402/second.mkv", with: "/library/parts/402/second.mp4")
        XCTAssertNil(try captions(Data(mixed.utf8)))
    }

    func testPremiereCappedSplitMatroskaSidecarKeepsSavedTracksAndRevalidatesEachFile() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let fixture = CappedSplitSidecarFixture(.applied, matroska: true)
        var request = try Self.sidecarPremiereRequest(base, metadata: Self.cappedSidecarPremierePayload(matroska: true), chooseAudio: false)
        let uncapped = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        for forced in [false, true] {
            do {
                _ = try await uncapped.resolve(forceTranscoding: forced)
                XCTFail("Split Matroska sidecars require a configured Plex bitrate cap.")
            } catch let failure as PlaybackFailure {
                XCTAssertTrue(failure.localizedDescription.contains("Plex streaming quality limit"))
            }
        }
        let preflight = await fixture.calls
        XCTAssertTrue(preflight.isEmpty)

        request.maxStreamingBitrate = 8_000_000
        let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        let resumed = try await server.resolve()
        let first = try await server.resolvePart(0, of: resumed)
        let following = try await server.resolvePart(1, of: first)
        for (stream, expected) in [(resumed, (402, 20.0, 22, 52, "/library/streams/41")),
                                   (first, (401, 0.0, 11, 51, "/library/streams/32")),
                                   (following, (402, 20.0, 22, 52, "/library/streams/41"))] {
            XCTAssertEqual(stream.method, "Transcode")
            XCTAssertEqual(stream.plexPart?.id, expected.0)
            XCTAssertEqual(stream.partOffset, expected.1)
            XCTAssertEqual(stream.plexPart?.selectedAudioID, expected.2)
            XCTAssertEqual(stream.plexPart?.subtitles.first(where: \.selected)?.serverID, expected.3)
            XCTAssertEqual(Self.parameters(stream.url)["subtitles"], "none")
            XCTAssertEqual(stream.sessionID, resumed.sessionID)
            XCTAssertTrue(stream.usesPlexPreplaySubtitle)
            XCTAssertNil(stream.selectedBurnedSubtitleID)
            let track = try XCTUnwrap(stream.externalSubtitles.first { $0.id == stream.preferredExternalSubtitle })
            XCTAssertEqual(track.plexSource?.path, expected.4)
        }
        let calls = await fixture.calls
        XCTAssertTrue(calls.allSatisfy { $0.method == "GET" })
        XCTAssertEqual(calls.filter { $0.path.hasSuffix("/decision") }.map { $0.query["partIndex"] }, ["1", "0", "1"])
        XCTAssertEqual(Set([first.encoderSessionID, resumed.encoderSessionID, following.encoderSessionID]).count, 3)
    }

    func testPremiereCappedSplitSidecarKeepsSavedTracksAndUsesTheReachedFilesCue() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let fixture = CappedSplitSidecarFixture(.applied)
        var request = try Self.sidecarPremiereRequest(base, metadata: Self.cappedSidecarPremierePayload(), chooseAudio: false)
        request.maxStreamingBitrate = 8_000_000
        let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
        let resumed = try await server.resolve()
        XCTAssertEqual(resumed.method, "Transcode")
        XCTAssertEqual(resumed.partOffset, 20)
        XCTAssertEqual(resumed.plexPart?.id, 402)
        XCTAssertEqual(resumed.plexPart?.selectedAudioID, 22)
        XCTAssertEqual(resumed.plexPart?.subtitles.first(where: \.selected)?.serverID, 52)
        XCTAssertTrue(resumed.usesPlexPreplaySubtitle)
        XCTAssertNil(resumed.selectedBurnedSubtitleID)
        XCTAssertEqual(Self.parameters(resumed.url)["subtitles"], "none")
        let resumedSidecar = try XCTUnwrap(resumed.externalSubtitles.first { $0.id == resumed.preferredExternalSubtitle })
        XCTAssertEqual(resumedSidecar.plexSource?.path, "/library/streams/41")
        let first = try await server.resolvePart(0, of: resumed)
        XCTAssertEqual(first.sessionID, resumed.sessionID)
        XCTAssertNotEqual(first.encoderSessionID, resumed.encoderSessionID)
        XCTAssertEqual(first.plexPart?.selectedAudioID, 11)
        XCTAssertEqual(first.plexPart?.subtitles.first(where: \.selected)?.serverID, 51)
        let firstSidecar = try XCTUnwrap(first.externalSubtitles.first { $0.id == first.preferredExternalSubtitle })
        XCTAssertEqual(firstSidecar.plexSource?.path, "/library/streams/32")
        XCTAssertEqual(firstSidecar.id, resumedSidecar.id)
        let next = try await server.resolvePart(1, of: first)
        XCTAssertEqual(next.sessionID, resumed.sessionID)
        XCTAssertTrue(next.usesPlexPreplaySubtitle)
        XCTAssertNil(next.selectedBurnedSubtitleID)
        let calls = await fixture.calls
        XCTAssertTrue(calls.allSatisfy { $0.method == "GET" })
        XCTAssertEqual(calls.filter { $0.path.hasSuffix("/decision") }.map { $0.query["partIndex"] }, ["1", "0", "1"])
    }

    func testPremiereCappedSplitSidecarAppliesExplicitAudioOnlyAndRevalidatesTheChosenRoute() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        for mode in [CappedSplitSidecarFixture.Mode.lostAudioReceipt, .staleSidecarAfterWrite] {
            let fixture = CappedSplitSidecarFixture(mode)
            var request = try Self.sidecarPremiereRequest(base, metadata: Self.cappedSidecarPremierePayload(), chooseAudio: true)
            request.maxStreamingBitrate = 8_000_000
            let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            if mode == .staleSidecarAfterWrite {
                do {
                    _ = try await server.resolve()
                    XCTFail("The chosen sidecar vanished from the exact file readback.")
                } catch is PlaybackFailure { }
            } else {
                let stream = try await server.resolve()
                XCTAssertEqual(stream.plexPart?.selectedAudioID, 21)
                XCTAssertEqual(stream.plexPart?.subtitles.first(where: \.selected)?.serverID, 52)
                XCTAssertNil(stream.selectedBurnedSubtitleID)
                XCTAssertTrue(stream.usesPlexPreplaySubtitle)
                let sidecar = try XCTUnwrap(stream.externalSubtitles.first { $0.id == stream.preferredExternalSubtitle })
                XCTAssertEqual(sidecar.plexSource?.path, "/library/streams/41")
            }
            let calls = await fixture.calls
            let updates = calls.filter { $0.method == "PUT" }
            XCTAssertEqual(updates.map(\.path), ["/proxy/library/parts/402"])
            XCTAssertEqual(updates.map(\.query), [["allParts": "0", "audioStreamID": "21"]])
            XCTAssertEqual(calls.filter { $0.path.hasSuffix("/decision") }.count, mode == .staleSidecarAfterWrite ? 0 : 1)
        }
    }

    func testPremiereCappedSplitSidecarRefusesServerSubtitlesAndAnUnverifiedEncoder() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        for mode in [CappedSplitSidecarFixture.Mode.burnedSubtitle, .deliveredSubtitle, .unknownSubtitleDecision,
                     .wrongAudio, .wrongActiveFile] {
            let fixture = CappedSplitSidecarFixture(mode)
            var request = try Self.sidecarPremiereRequest(base, metadata: Self.cappedSidecarPremierePayload(), chooseAudio: false)
            request.maxStreamingBitrate = 8_000_000
            let server = PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            do {
                _ = try await server.resolve()
                XCTFail("The active encoder did not verify audio, exact file and suppression for \(mode).")
            } catch is PlaybackFailure { }
            let calls = await fixture.calls
            XCTAssertTrue(calls.allSatisfy { $0.method == "GET" })
            let decision = calls.filter { $0.path.hasSuffix("/decision") }
            let stopped = calls.filter { $0.path.hasSuffix("/stop") }
            XCTAssertEqual(decision.count, 1)
            XCTAssertEqual(stopped.count, 1)
            XCTAssertEqual(stopped.first?.query["session"], decision.first?.query["session"])
        }
    }

    private actor CappedSplitSidecarFixture {
        enum Mode {
            case applied, lostAudioReceipt, staleSidecarAfterWrite, burnedSubtitle, deliveredSubtitle
            case unknownSubtitleDecision, wrongAudio, wrongActiveFile
        }
        struct Call {
            let method: String
            let path: String
            let query: [String: String]
        }
        let mode: Mode
        let matroska: Bool
        private var audio = [401: 11, 402: 22]
        private var secondSidecar = "/library/streams/41"
        private(set) var calls: [Call] = []

        init(_ mode: Mode, matroska: Bool = false) {
            self.mode = mode
            self.matroska = matroska
        }

        func send(_ request: URLRequest) throws -> Data {
            let url = try XCTUnwrap(request.url)
            let method = try XCTUnwrap(request.httpMethod)
            let query = PlexMultipartTests.parameters(url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "split-sidecar-test-token")
            calls.append(.init(method: method, path: url.path, query: query))
            switch url.path {
            case "/proxy/library/metadata/23070":
                return PlexMultipartTests.cappedSidecarPremierePayload(secondSidecar: secondSidecar,
                                                                      savedAudio: (audio[401]!, audio[402]!), matroska: matroska)
            case "/proxy/library/parts/402" where method == "PUT":
                XCTAssertEqual(query, ["allParts": "0", "audioStreamID": "21"])
                audio[402] = 21
                if mode == .staleSidecarAfterWrite { secondSidecar = "/library/streams/999" }
                if mode == .lostAudioReceipt { throw URLError(.networkConnectionLost) }
                return Data()
            case "/proxy/video/:/transcode/universal/decision":
                let index = try XCTUnwrap(query["partIndex"].flatMap(Int.init))
                XCTAssertEqual(query["subtitles"], "none")
                let active = mode == .wrongActiveFile ? 1 - index : index
                let parts: [[String: Any]] = [401, 402].enumerated().map { file, id in
                    var streams: [[String: Any]] = [
                        ["id": "1", "streamType": 1, "decision": "copy"],
                        ["id": String(mode == .wrongAudio ? 999 : audio[id]!), "streamType": 2, "selected": true, "decision": "copy"],
                    ]
                    var subtitle: [String: Any] = ["id": file == 0 ? "51" : "52", "streamType": 3, "selected": true]
                    switch mode {
                    case .burnedSubtitle: subtitle["decision"] = "burn"
                    case .deliveredSubtitle: subtitle["decision"] = "copy"
                    case .unknownSubtitleDecision: break
                    default: subtitle["decision"] = "ignore"
                    }
                    streams.append(subtitle)
                    var part: [String: Any] = ["id": id, "decision": "transcode", "Stream": streams]
                    if file == active { part["selected"] = true }
                    return part
                }
                return try JSONSerialization.data(withJSONObject: ["MediaContainer": ["Metadata": [
                    ["ratingKey": "23070", "Media": [["id": "31042", "Part": parts]]],
                ]]])
            case "/proxy/video/:/transcode/universal/stop": return Data()
            default: throw PlaybackFailure("Unexpected capped sidecar request \(url.path)")
            }
        }
    }

    private actor SplitSidecarFixture {
        var metadata: Data
        private(set) var calls: [String] = []

        init(_ metadata: Data) { self.metadata = metadata }

        func replace(with value: Data) { metadata = value }

        func send(_ request: URLRequest) throws -> Data {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "split-sidecar-test-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Client-Identifier"), "fixture")
            if url.path.hasPrefix("/proxy/library/streams/") {
                XCTAssertNil(URLComponents(url: url, resolvingAgainstBaseURL: false)?.query)
            }
            calls.append(url.path)
            switch url.path {
            case "/proxy/library/metadata/23070": return metadata
            case "/proxy/library/streams/32": return Data("1\n00:00:01,000 --> 00:00:03,000\nFirst French\n".utf8)
            case "/proxy/library/streams/41": return Data("1\n00:00:01,000 --> 00:00:03,000\nSecond French\n".utf8)
            default: throw PlaybackFailure("Unexpected-fixture request \(url.path)")
            }
        }
    }

    private static func sidecarPremiereRequest(_ base: URL, metadata: Data, chooseAudio: Bool) throws -> PlaybackRequest {
        var request = try Self.embeddedPremiereRequest(base, metadata: metadata, selectAudio: chooseAudio,
                                                       accessToken: "split-sidecar-test-token")
        let sidecar = request.trackSelection?.plexEmbeddedSubtitle
        request.trackSelection?.plexSidecarSubtitle = sidecar
        request.trackSelection?.plexEmbeddedSubtitle = nil
        return request
    }

    private actor SplitEncoderFixture {
        enum Mode {
            case applied, lostReceipt, captionDrift, unrelatedAudioDrift
            case wrongActiveFile, missingTitleIdentity, missingVersionIdentity
            case selectedAudioDrift, wrongDecisionAudio, wrongDecisionCaption, decisionCopiesVideo
            case unrelatedCaptionDrift, ignoresSubtitleOff, wrongDecisionSubtitleDelivery
        }
        struct Call {
            let method: String
            let path: String
            let query: [String: String]
        }

        let mode: Mode
        let selectedText: Bool
        let explicitAudio: Bool
        let subRip: Bool
        let turnsOff: Bool
        let pgs: Bool
        private(set) var savedAudio = [401: 11, 402: 22]
        private(set) var savedCaptions = [401: 31, 402: 32]
        private(set) var calls: [Call] = []

        init(_ mode: Mode, selectedText: Bool = false, explicitAudio: Bool = false, subRip: Bool = false,
             turnsOff: Bool = false, pgs: Bool = false) {
            self.mode = mode
            self.selectedText = selectedText
            self.explicitAudio = explicitAudio
            self.subRip = subRip
            self.turnsOff = turnsOff
            self.pgs = pgs
            if selectedText { savedCaptions[402] = 42 }
        }

        func send(_ request: URLRequest) throws -> Data {
            let url = try XCTUnwrap(request.url)
            let method = try XCTUnwrap(request.httpMethod)
            let query = PlexMultipartTests.parameters(url)
            calls.append(.init(method: method, path: url.path, query: query))
            if url.path.hasSuffix("/metadata/23070") {
                let audio = (savedAudio[401]!, savedAudio[402]!)
                let captions = (savedCaptions[401]!, savedCaptions[402]!)
                if pgs { return PlexMultipartTests.pgsPremierePayload(savedAudio: audio, savedCaptions: captions) }
                if subRip { return PlexMultipartTests.subRipPremierePayload(savedAudio: audio, savedCaptions: captions) }
                return selectedText ? PlexMultipartTests.embeddedPremierePayload(savedAudio: audio, savedCaptions: captions)
                    : PlexMultipartTests.premierePayload(savedAudio: audio, savedCaptions: captions)
            }
            if method == "PUT" {
                let part = try XCTUnwrap(Int(url.lastPathComponent))
                XCTAssertTrue([401, 402].contains(part))
                let audio = part == 401 ? 12 : 21
                let caption = turnsOff ? 0 : (part == 401 ? 32 : 41)
                var expected = ["allParts": "0"]
                if !selectedText || explicitAudio {
                    expected["audioStreamID"] = String(audio)
                    savedAudio[part] = audio
                }
                if selectedText {
                    expected["subtitleStreamID"] = String(caption)
                    if mode != .ignoresSubtitleOff { savedCaptions[part] = caption }
                }
                XCTAssertEqual(query, expected)
                if mode == .captionDrift { savedCaptions[part] = 35 }
                if mode == .unrelatedCaptionDrift { savedCaptions[401] = 0 }
                if mode == .selectedAudioDrift { savedAudio[part] = audio }
                if mode == .unrelatedAudioDrift { savedAudio[401] = 12 }
                if mode == .lostReceipt { throw URLError(.networkConnectionLost) }
                return Data()
            }
            if url.path.hasSuffix("/stop") { return Data() }
            XCTAssertTrue(url.path.hasSuffix("/decision"))
            let index = try XCTUnwrap(query["partIndex"].flatMap(Int.init))
            XCTAssertEqual(query["subtitles"], turnsOff ? "none" : "burn")
            let active = mode == .wrongActiveFile ? 1 - index : index
            let parts: [[String: Any]] = [401, 402].enumerated().map { partIndex, part in
                var streams: [[String: Any]] = [
                    ["id": "1", "streamType": 1, "decision": mode == .decisionCopiesVideo || (turnsOff && !subRip) ? "copy" : "transcode"],
                    ["id": String(mode == .wrongDecisionAudio ? 999 : savedAudio[part]!),
                     "streamType": 2, "decision": "copy", "selected": true],
                ]
                if mode == .wrongDecisionSubtitleDelivery {
                    streams.append(["id": "998", "streamType": 3, "decision": "copy"])
                }
                if mode == .wrongDecisionCaption || !turnsOff {
                    streams.append(["id": String(mode == .wrongDecisionCaption ? 998 : savedCaptions[part]!),
                                    "streamType": 3, "decision": "burn", "selected": true])
                }
                var row: [String: Any] = ["id": String(part), "decision": "transcode", "Stream": streams]
                if partIndex == active { row["selected"] = true }
                return row
            }
            var media: [String: Any] = ["Part": parts]
            if mode != .missingVersionIdentity { media["id"] = "31042" }
            var item: [String: Any] = ["Media": [media]]
            if mode != .missingTitleIdentity { item["ratingKey"] = "23070" }
            return try JSONSerialization.data(withJSONObject: ["MediaContainer": ["Metadata": [item]]])
        }
    }

    private static func premiereRequest(_ base: URL, resume: Double, metadata: Data) throws -> PlaybackRequest {
        let movie = try XCTUnwrap(PlexCatalog.decodePage(metadata, endpoint: .detail("23070")).items.first)
        let source = try XCTUnwrap(movie.mediaSources?.first { $0.id == "31042" })
        let audio = try XCTUnwrap(source.plexPreplayAudio)
        let french = try XCTUnwrap(audio.choices.first { $0.language == "fr" })
        var draft = PlaybackTrackSelection()
        draft.changeSource(to: source.id)
        draft.plexPartID = audio.partID
        draft.plexAudioChoice = french
        draft.plexMultipartFiles = audio.files
        draft.audioIndex = french.id
        var request = playbackRequest(base, resume: resume)
        request.trackSelection = draft
        return request
    }

    private actor PremiereStackMetadata {
        private var metadata: Data
        private(set) var calls: [String] = []

        init(_ metadata: Data) { self.metadata = metadata }

        func replace(with metadata: Data) { self.metadata = metadata }

        func send(_ request: URLRequest) throws -> Data {
            let address = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(address.path, "/proxy/library/metadata/23070")
            calls.append(address.path)
            return metadata
        }
    }

    private static func playbackRequest(_ base: URL, resume: Double, accessToken: String = "") -> PlaybackRequest {
        PlaybackRequest(title: "Split movie", itemID: "23070", serverURL: base, userID: "viewer", authorization: "",
                        accessToken: accessToken, usesJellyfinEDL: false, resumeTicks: Int64((resume * 10_000_000).rounded()),
                        mediaSourceID: "31042", deviceID: "fixture", serverKind: .plex)
    }

    private static func embeddedPremierePayload(secondPath: String = "/library/parts/402/second.mp4",
                                                 ambiguousFrench: Bool = false, hasAudio: Bool = true,
                                                 savedAudio: (Int, Int) = (11, 22),
                                                 savedCaptions: (Int, Int) = (31, 42), matchingSidecars: Bool = false) -> Data {
        let firstSidecar = matchingSidecars
            ? #"{"id":35,"streamType":3,"index":11,"codec":"srt","languageCode":"fra","key":"/library/streams/35"},"# : ""
        let secondSidecar = matchingSidecars
            ? #"{"id":46,"streamType":3,"index":11,"codec":"srt","languageCode":"fra","key":"/library/streams/46"},"# : ""
        let metadata = String(decoding: premierePayload(secondPath: secondPath, savedAudio: savedAudio,
                                                       savedCaptions: (31, 42)), as: UTF8.self)
        let first = metadata.replacingOccurrences(of: #""id":31,"streamType":3,"index":9,"codec":"mov_text","displayTitle":"Saved caption","selected":true"#, with: """
          "id":31,"streamType":3,"codec":"mov_text","languageCode":"eng","displayTitle":"First English","selected":\(savedCaptions.0 == 31)},
          {"id":32,"streamType":3,"codec":"mov_text","languageCode":"fra","displayTitle":"First French","selected":\(savedCaptions.0 == 32)},
          {"id":33,"streamType":3,"codec":"mov_text","languageCode":"fra","displayTitle":"First French Forced","forced":true},
          \(firstSidecar){"id":34,"streamType":3,"codec":"pgs","languageCode":"fra","displayTitle":"First bitmap","forced":true
        """)
        let extra = ambiguousFrench
            ? #",{"id":45,"streamType":3,"codec":"mov_text","languageCode":"fra","displayTitle":"Second extra French""#
            : ""
        let both = first.replacingOccurrences(of: #""id":42,"streamType":3,"index":9,"codec":"mov_text","displayTitle":"Saved caption","selected":true"#, with: """
          "id":41,"streamType":3,"codec":"tx3g","languageTag":"fr-FR","displayTitle":"Second French","selected":\(savedCaptions.1 == 41)},
          {"id":42,"streamType":3,"codec":"mov_text","languageCode":"eng","displayTitle":"Second English","selected":\(savedCaptions.1 == 42)},
          {"id":43,"streamType":3,"codec":"mov_text","languageCode":"fra","displayTitle":"Second French Forced","forced":true},
          \(secondSidecar){"id":44,"streamType":3,"codec":"pgs","languageCode":"fra","displayTitle":"Second bitmap","forced":true\(ambiguousFrench ? "}" : "")\(extra)
        """)
        return Data((hasAudio ? both : both.replacingOccurrences(of: #""streamType":2"#, with: #""streamType":5"#)).utf8)
    }

    private static func subRipPremierePayload(ambiguousFrench: Bool = false, mixedFormat: Bool = false,
                                              savedAudio: (Int, Int) = (11, 22), savedCaptions: (Int, Int) = (31, 42)) -> Data {
        let metadata = String(decoding: embeddedPremierePayload(ambiguousFrench: ambiguousFrench, savedAudio: savedAudio,
                                                                savedCaptions: savedCaptions), as: UTF8.self)
        guard let split = metadata.range(of: #"{"id":402,"key"#)?.lowerBound else { return Data() }
        let first = metadata[..<split].replacingOccurrences(of: "first.mp4", with: "first.mkv")
            .replacingOccurrences(of: #""codec":"mov_text""#, with: #""codec":"srt""#)
        let second = mixedFormat ? String(metadata[split...]) : metadata[split...]
            .replacingOccurrences(of: "second.mp4", with: "second.mkv")
            .replacingOccurrences(of: #""codec":"mov_text""#, with: #""codec":"srt""#)
            .replacingOccurrences(of: #""codec":"tx3g""#, with: #""codec":"subrip""#)
        return Data((first + second).utf8)
    }

    private static func pgsPremierePayload(ambiguousFrench: Bool = false, mixedSubRip: Bool = false,
                                          savedAudio: (Int, Int) = (11, 22), savedCaptions: (Int, Int) = (31, 42)) -> Data {
        let metadata = String(decoding: subRipPremierePayload(ambiguousFrench: ambiguousFrench, savedAudio: savedAudio,
                                                              savedCaptions: savedCaptions), as: UTF8.self)
            .replacingOccurrences(of: #""codec":"pgs""#, with: #""codec":"dvd_subtitle""#)
        guard let split = metadata.range(of: #"{"id":402,"key"#)?.lowerBound else { return Data() }
        let first = metadata[..<split].replacingOccurrences(of: #""codec":"srt""#, with: #""codec":"pgs""#)
        let second = mixedSubRip ? String(metadata[split...]) : metadata[split...]
            .replacingOccurrences(of: #""codec":"srt""#, with: #""codec":"pgssub""#)
            .replacingOccurrences(of: #""codec":"subrip""#, with: #""codec":"hdmv_pgs_subtitle""#)
        return Data((first + second).utf8)
    }

    private static func sidecarPremierePayload(ambiguousFrench: Bool = false,
                                               secondFrenchPath: String = "/library/streams/41",
                                               secondCodec: String = "srt",
                                               secondFile: String = "/library/parts/402/second.mp4",
                                               savedAudio: (Int, Int) = (11, 22)) -> Data {
        let original = String(decoding: premierePayload(secondPath: secondFile, savedAudio: savedAudio,
                                                        savedCaptions: (31, 42)), as: UTF8.self)
        let first = original.replacingOccurrences(of: #""id":31,"streamType":3,"index":9,"codec":"mov_text","displayTitle":"Saved caption","selected":true"#, with: """
          "id":31,"streamType":3,"index":6,"codec":"srt","languageCode":"eng","displayTitle":"First English","key":"/library/streams/31"},
          {"id":32,"streamType":3,"index":7,"codec":"srt","languageCode":"fra","displayTitle":"First French","key":"/library/streams/32"},
          {"id":33,"streamType":3,"index":8,"codec":"srt","languageCode":"fra","displayTitle":"First French Forced","forced":true,"key":"/library/streams/33"
        """)
        let extra = ambiguousFrench
            ? #",{"id":45,"streamType":3,"index":9,"codec":"srt","languageCode":"fra","displayTitle":"Second extra French","key":"/library/streams/45""#
            : ""
        let both = first.replacingOccurrences(of: #""id":42,"streamType":3,"index":9,"codec":"mov_text","displayTitle":"Saved caption","selected":true"#, with: """
          "id":41,"streamType":3,"index":7,"codec":"\(secondCodec)","languageTag":"fr-FR","displayTitle":"Second French","key":"\(secondFrenchPath)"},
          {"id":42,"streamType":3,"index":6,"codec":"srt","languageCode":"eng","displayTitle":"Second English","key":"/library/streams/42"},
          {"id":43,"streamType":3,"index":8,"codec":"srt","languageCode":"fra","displayTitle":"Second French Forced","forced":true,"key":"/library/streams/43"\(ambiguousFrench ? "}" : "")\(extra)
        """)
        return Data(both.utf8)
    }

    private static func cappedSidecarPremierePayload(secondSidecar: String = "/library/streams/41",
                                                     savedAudio: (Int, Int) = (11, 22), matroska: Bool = false) -> Data {
        let original = String(decoding: sidecarPremierePayload(secondFrenchPath: secondSidecar, savedAudio: savedAudio), as: UTF8.self)
        let mixed = original.replacingOccurrences(of: #""key":"/library/streams/33""#, with: """
          "key":"/library/streams/33"},
          {"id":51,"streamType":3,"index":12,"codec":"mov_text","displayTitle":"First saved embedded","selected":true
        """).replacingOccurrences(of: #""key":"/library/streams/43""#, with: """
          "key":"/library/streams/43"},
          {"id":52,"streamType":3,"index":12,"codec":"mov_text","displayTitle":"Second saved embedded","selected":true
        """)
        let files = matroska ? mixed.replacingOccurrences(of: "/library/parts/401/first.mp4", with: "/library/parts/401/first.mkv")
            .replacingOccurrences(of: "/library/parts/402/second.mp4", with: "/library/parts/402/second.mkv")
            .replacingOccurrences(of: #""codec":"mov_text""#, with: #""codec":"srt""#) : mixed
        return Data(files.utf8)
    }

    private static func premierePayload(secondPath: String = "/library/parts/402/second.mp4",
                                        duplicateFrench: Bool = false, savedAudio: (Int, Int) = (11, 22),
                                        savedCaptions: (Int, Int)? = nil) -> Data {
        let duplicate = duplicateFrench
            ? #",{"id":23,"streamType":2,"index":3,"languageCode":"fra","displayTitle":"French Commentary"}"#
            : ""
        func caption(_ id: Int?) -> String {
            guard let id else { return "" }
            return #",{"id":\#(id),"streamType":3,"index":9,"codec":"mov_text","displayTitle":"Saved caption","selected":true}"#
        }
        return Data("""
        {"MediaContainer":{"Metadata":[{"ratingKey":"23070","type":"movie","title":"Split movie","duration":44000,"Media":[
          {"id":31042,"duration":44000,"Part":[
            {"id":401,"key":"/library/parts/401/first.mp4","duration":20000,"Stream":[
              {"id":11,"streamType":2,"index":1,"languageCode":"eng","displayTitle":"English","selected":\(savedAudio.0 == 11)},
              {"id":12,"streamType":2,"index":2,"languageCode":"fra","displayTitle":"French","selected":\(savedAudio.0 == 12)},
              {"id":13,"streamType":2,"index":3,"languageCode":"spa","displayTitle":"Spanish"}\(caption(savedCaptions?.0))]},
            {"id":402,"key":"\(secondPath)","duration":24000,"Stream":[
              {"id":21,"streamType":2,"index":1,"languageTag":"fr-FR","displayTitle":"French","selected":\(savedAudio.1 == 21)},
              {"id":22,"streamType":2,"index":2,"languageCode":"eng","displayTitle":"English","selected":\(savedAudio.1 == 22)}\(duplicate)\(caption(savedCaptions?.1))]}]},
          {"id":31043,"duration":30000,"Part":[{"id":403,"key":"/library/parts/403/alternate.mp4","duration":30000}]}
        ]}]}}
        """.utf8)
    }

    private static func payload(partDuration: Int) -> Data {
        Data("""
        {"MediaContainer":{"Metadata":[{"ratingKey":"23070","duration":\(partDuration * 2),"Media":[
          {"id":31042,"duration":\(partDuration * 2),"Part":[
            {"key":"/library/parts/first.mp4","duration":\(partDuration)},
            {"key":"/library/parts/second.mp4","duration":\(partDuration)}]}
        ]}]}}
        """.utf8)
    }

    private static func parameters(_ url: URL) -> [String: String] {
        Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    private actor TimelineLog {
        private(set) var events: [[String: String]] = []
        func record(_ event: [String: String]) { events.append(event) }
    }
}
