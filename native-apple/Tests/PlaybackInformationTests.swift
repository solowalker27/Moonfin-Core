import AVFoundation
import XCTest
@testable import MoonfinNative

final class PlaybackInformationTests: XCTestCase {
    #if os(iOS)
    @MainActor
    func testStockJellyfinIPhoneMovieOffClearsTheExactNativeLegibleGroup() async throws {
        try await verifyStockJellyfinMovieOffClearsTheExactNativeLegibleGroup()
    }
    #elseif os(tvOS)
    @MainActor
    func testStockJellyfinAppleTVMovieOffClearsTheExactNativeLegibleGroup() async throws {
        try await verifyStockJellyfinMovieOffClearsTheExactNativeLegibleGroup()
    }
    #endif

    #if os(iOS) || os(tvOS)
    @MainActor
    private func verifyStockJellyfinMovieOffClearsTheExactNativeLegibleGroup() async throws {
        struct Movie: Decodable {
            let title: String
            let item: String
            let source: String
            let startTicks: Int64
        }

        let env = ProcessInfo.processInfo.environment
        #if os(tvOS)
        let fixtureKey = "MOONFIN_TV_MOVIE_SUBTITLES_OFF"
        #else
        let fixtureKey = "MOONFIN_IPHONE_MOVIE_SUBTITLES_OFF"
        #endif
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let user = env["MOONFIN_BROWSE_SEARCH_USER"],
              let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let data = env[fixtureKey]?.data(using: .utf8) else {
            throw XCTSkip("Run with the canonical stock Jellyfin Movie subtitle fixture.")
        }
        let movie = try XCTUnwrap(JSONDecoder().decode([Movie].self, from: data).first)
        XCTAssertEqual(movie.item, movie.source)
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: "fixture-native-movie-subtitles-off")
        var request = PlaybackRequest(title: movie.title, itemID: movie.item, serverURL: address,
                                      userID: viewer.userID, authorization: viewer.authorization, accessToken: viewer.token,
                                      usesJellyfinEDL: true, mediaSourceID: movie.source, deviceID: viewer.deviceID,
                                      serverKind: .jellyfin, accountID: viewer.accountID, isMovie: true)
        let english = AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: [])
        let automatic = NativePlayerSession(request: request)
        defer { automatic.stop() }
        automatic.player.setMediaSelectionCriteria(english, forMediaCharacteristic: .legible)
        await automatic.start()
        automatic.player.pause()
        let automaticItem = try XCTUnwrap(automatic.player.currentItem)
        let loadedAutomatic = try await automaticItem.asset.loadMediaSelectionGroup(for: .legible)
        let automaticGroup = try XCTUnwrap(loadedAutomatic)
        XCTAssertNotNil(automaticItem.currentMediaSelection.selectedMediaOption(in: automaticGroup))
        let nativeAudio = try await automaticItem.asset.loadMediaSelectionGroup(for: .audible)
        let automaticAudio = try XCTUnwrap(automaticItem.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(nativeAudio)))
        XCTAssertEqual(automatic.playbackInformation?.methodTitle, "Direct Play")
        automatic.stop()

        var selection = PlaybackTrackSelection()
        selection.changeSource(to: movie.source)
        selection.subtitles = .off
        selection.prefersNativeJellyfinMovieSubtitleOff = true
        request.trackSelection = selection
        let explicit = NativePlayerSession(request: request)
        defer { explicit.stop() }
        explicit.player.setMediaSelectionCriteria(english, forMediaCharacteristic: .legible)
        await explicit.start()
        explicit.player.pause()
        let item = try XCTUnwrap(explicit.player.currentItem)
        let loadedGroup = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loadedGroup)
        XCTAssertTrue(group.allowsEmptySelection)
        XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: group))
        let offAudio = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let audible = try XCTUnwrap(item.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(offAudio)))
        XCTAssertEqual(audible.displayName, automaticAudio.displayName, "Explicit subtitle Off keeps the Automatic audio selection.")
        XCTAssertNil(explicit.selectedExternalSubtitle)
        XCTAssertEqual(explicit.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(explicit.remoteSubtitleTarget?.sourceID, movie.source)
        XCTAssertEqual(explicit.navigationPosition, Double(movie.startTicks) / 10_000_000, accuracy: 0.7)
    }
    #endif

    #if os(iOS)
    @MainActor
    func testStockJellyfinIPhoneMovieSubRipKeepsTheExactNativeAudioAndCue() async throws {
        try await verifyStockJellyfinMovieSubRipKeepsTheExactNativeAudioAndCue()
    }
    #elseif os(tvOS)
    @MainActor
    func testStockJellyfinAppleTVMovieSubRipKeepsTheExactNativeAudioAndCue() async throws {
        try await verifyStockJellyfinMovieSubRipKeepsTheExactNativeAudioAndCue()
    }
    #endif

    #if os(iOS) || os(tvOS)
    @MainActor
    private func verifyStockJellyfinMovieSubRipKeepsTheExactNativeAudioAndCue() async throws {
        struct Movie: Decodable {
            let title: String
            let item: String
            let source: String
            let track: Int
            let cue: String
            let startTicks: Int64
        }
        let env = ProcessInfo.processInfo.environment
        #if os(tvOS)
        let fixtureKey = "MOONFIN_TV_MOVIE_EXTERNAL_SUBRIP"
        #else
        let fixtureKey = "MOONFIN_IPHONE_MOVIE_EXTERNAL_SUBRIP"
        #endif
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let user = env["MOONFIN_BROWSE_SEARCH_USER"], let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let data = env[fixtureKey]?.data(using: .utf8) else {
            throw XCTSkip("Run with the exact stock Jellyfin Movie SubRip fixture.")
        }
        let movie = try XCTUnwrap(JSONDecoder().decode([Movie].self, from: data).first)
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: "fixture-native-movie-subrip")
        let details = try await MediaServer(session: viewer).item(movie.item)
        let source = try XCTUnwrap(details.mediaSources?.first { $0.id == movie.source })
        let track = try XCTUnwrap(source.subtitleStreams?.tracks.first { $0.id == movie.track })
        XCTAssertTrue(track.isJellyfinExternalSubRip)
        let english = AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: [])
        var request = PlaybackRequest(title: movie.title, itemID: movie.item, serverURL: address,
                                      userID: viewer.userID, authorization: viewer.authorization, accessToken: viewer.token,
                                      usesJellyfinEDL: true, mediaSourceID: movie.source, deviceID: viewer.deviceID,
                                      serverKind: .jellyfin, accountID: viewer.accountID, isMovie: true)
        let automatic = NativePlayerSession(request: request)
        defer { automatic.stop() }
        automatic.player.setMediaSelectionCriteria(english, forMediaCharacteristic: .legible)
        await automatic.start()
        automatic.player.pause()
        let referenceItem = try XCTUnwrap(automatic.player.currentItem)
        let referenceLegible = try await referenceItem.asset.loadMediaSelectionGroup(for: .legible)
        let referenceAudio = try await referenceItem.asset.loadMediaSelectionGroup(for: .audible)
        XCTAssertNotNil(referenceItem.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(referenceLegible)))
        let audible = try XCTUnwrap(referenceItem.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(referenceAudio)))
        XCTAssertEqual(automatic.playbackInformation?.methodTitle, "Direct Play")
        automatic.stop()

        var selection = PlaybackTrackSelection()
        selection.changeSource(to: movie.source)
        selection.subtitles = .track(movie.track)
        selection.jellyfinExternalSubRip = track
        request.trackSelection = selection
        var reported: [(ticks: Int64, cue: String?)] = []
        weak var observed: NativePlayerSession?
        let explicit = NativePlayerSession(request: request, onPosition: { reported.append(($0, observed?.subtitleText)) })
        observed = explicit
        defer { explicit.stop() }
        explicit.player.setMediaSelectionCriteria(english, forMediaCharacteristic: .legible)
        await explicit.start()
        explicit.player.pause()
        let first = try XCTUnwrap(reported.first)
        XCTAssertEqual(first.ticks, movie.startTicks)
        XCTAssertEqual(first.cue, movie.cue, "The exact authored cue must be ready when startup reports its original EDL position.")
        let item = try XCTUnwrap(explicit.player.currentItem)
        let legible = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let audio = try await item.asset.loadMediaSelectionGroup(for: .audible)
        XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(legible)))
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(audio))?.displayName, audible.displayName)
        XCTAssertEqual(explicit.selectedExternalSubtitle, movie.track)
        XCTAssertNil(explicit.selectedSecondaryExternalSubtitle)
        XCTAssertFalse(explicit.secondarySubtitleTracks.isEmpty)
        XCTAssertFalse(explicit.secondarySubtitleTracks.contains { $0.id == movie.track })
        XCTAssertEqual(explicit.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(explicit.remoteSubtitleTarget?.sourceID, movie.source)
    }
    #endif

    #if os(iOS)
    @MainActor
    func testStockJellyfinIPhoneMovieEmbeddedTextKeepsExactNativeAudioAndOption() async throws {
        try await verifyStockJellyfinMovieEmbeddedTextKeepsExactNativeAudioAndOption()
    }
    #elseif os(tvOS)
    @MainActor
    func testStockJellyfinAppleTVMovieEmbeddedTextKeepsExactNativeAudioAndOption() async throws {
        try await verifyStockJellyfinMovieEmbeddedTextKeepsExactNativeAudioAndOption()
    }
    #endif

    #if os(iOS) || os(tvOS)
    @MainActor
    private func verifyStockJellyfinMovieEmbeddedTextKeepsExactNativeAudioAndOption() async throws {
        struct Movie: Decodable {
            let title: String
            let item: String
            let source: String
            let track: Int
            let startTicks: Int64
        }
        let env = ProcessInfo.processInfo.environment
        #if os(tvOS)
        let fixtureKey = "MOONFIN_TV_MOVIE_EMBEDDED_TEXT"
        #else
        let fixtureKey = "MOONFIN_IPHONE_MOVIE_EMBEDDED_TEXT"
        #endif
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let user = env["MOONFIN_BROWSE_SEARCH_USER"], let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let data = env[fixtureKey]?.data(using: .utf8) else {
            throw XCTSkip("Run with the exact stock Jellyfin embedded Movie text fixture.")
        }
        let movie = try XCTUnwrap(JSONDecoder().decode([Movie].self, from: data).first)
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: "fixture-native-movie-text")
        let details = try await MediaServer(session: viewer).item(movie.item)
        let source = try XCTUnwrap(details.mediaSources?.first { $0.id == movie.source })
        let track = try XCTUnwrap(source.mediaInformation?.tracks.first { $0.id == movie.track })
        let expected = try XCTUnwrap(JellyfinMovieEmbeddedText(track))
        XCTAssertEqual(expected.identity.language, "fr")
        let german = AVPlayerMediaSelectionCriteria(preferredLanguages: ["de"], preferredMediaCharacteristics: [])
        var request = PlaybackRequest(title: movie.title, itemID: movie.item, serverURL: address,
                                      userID: viewer.userID, authorization: viewer.authorization, accessToken: viewer.token,
                                      usesJellyfinEDL: true, mediaSourceID: movie.source, deviceID: viewer.deviceID,
                                      serverKind: .jellyfin, accountID: viewer.accountID, isMovie: true)
        let automatic = NativePlayerSession(request: request)
        defer { automatic.stop() }
        automatic.player.setMediaSelectionCriteria(german, forMediaCharacteristic: .legible)
        await automatic.start()
        automatic.player.pause()
        let referenceItem = try XCTUnwrap(automatic.player.currentItem)
        let referenceLegible = try await referenceItem.asset.loadMediaSelectionGroup(for: .legible)
        let referenceAudio = try await referenceItem.asset.loadMediaSelectionGroup(for: .audible)
        let defaultLegible = try XCTUnwrap(referenceItem.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(referenceLegible)))
        XCTAssertEqual(Locale.Language(identifier: defaultLegible.extendedLanguageTag ?? "und").languageCode?.identifier, "de")
        let audible = try XCTUnwrap(referenceItem.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(referenceAudio)))
        XCTAssertEqual(automatic.playbackInformation?.methodTitle, "Direct Play")
        automatic.stop()

        var selection = PlaybackTrackSelection()
        selection.changeSource(to: movie.source)
        selection.subtitles = .track(movie.track)
        selection.jellyfinMovieEmbeddedText = expected
        request.trackSelection = selection
        var ticks: [Int64] = []
        let explicit = NativePlayerSession(request: request, onPosition: { ticks.append($0) })
        defer { explicit.stop() }
        explicit.player.setMediaSelectionCriteria(german, forMediaCharacteristic: .legible)
        await explicit.start()
        explicit.player.pause()
        XCTAssertEqual(ticks.first, movie.startTicks)
        let item = try XCTUnwrap(explicit.player.currentItem)
        let exactNativeOption = await NativeMediaTracks.matchingEpisodeTrack(expected.identity, kind: .legible, in: item.asset)
        let match = try XCTUnwrap(exactNativeOption)
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: match.group), match.option)
        XCTAssertFalse(match.option.hasMediaCharacteristic(.containsOnlyForcedSubtitles))
        let audio = try await item.asset.loadMediaSelectionGroup(for: .audible)
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(audio))?.displayName, audible.displayName)
        XCTAssertNil(explicit.selectedExternalSubtitle)
        XCTAssertNil(explicit.subtitleText)
        XCTAssertEqual(explicit.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(explicit.remoteSubtitleTarget?.sourceID, movie.source)
    }
    #endif

    #if os(iOS) || os(tvOS)
    #if os(iOS)
    @available(iOS 27, *)
    @MainActor
    func testStockIPhoneJellyfinEpisodeStepCarryRendersExactNativePCMAndPrimaryOff() async throws {
        try await verifyStockJellyfinEpisodeStepCarry(platform: "iPhone", deviceID: "iphone-episode-step-pcm",
                                                     fixtureKey: "MOONFIN_IPHONE_EPISODE_STEP_CARRY")
    }

    @available(iOS 27, *)
    @MainActor
    func testStockIPhoneJellyfinNativeTextEpisodeStepCarryRendersExactNativeAAC() async throws {
        try await verifyStockJellyfinEpisodeStepCarry(platform: "iPhone", deviceID: "iphone-episode-step-pcm",
                                                     fixtureKey: "MOONFIN_IPHONE_NATIVE_TEXT_EPISODE_STEP_CARRY", nativeText: true)
    }
    #else
    @available(tvOS 27, *)
    @MainActor
    func testStockAppleTVJellyfinEpisodeStepCarryRendersExactNativePCMAndPrimaryOff() async throws {
        try await verifyStockJellyfinEpisodeStepCarry(platform: "Apple TV", deviceID: "appletv-episode-step-pcm",
                                                     fixtureKey: "MOONFIN_TV_EPISODE_STEP_CARRY")
    }

    @available(tvOS 27, *)
    @MainActor
    func testStockAppleTVJellyfinNativeTextEpisodeStepCarryRendersExactNativeAAC() async throws {
        try await verifyStockJellyfinEpisodeStepCarry(platform: "Apple TV", deviceID: "appletv-episode-step-pcm",
                                                     fixtureKey: "MOONFIN_TV_NATIVE_TEXT_EPISODE_STEP_CARRY", nativeText: true)
    }
    #endif

    @available(iOS 27, tvOS 27, *)
    @MainActor
    private func verifyStockJellyfinEpisodeStepCarry(platform: String, deviceID: String, fixtureKey: String,
                                                    nativeText: Bool = false) async throws {
        struct Stock: Decodable {
            struct Episode: Decodable {
                struct Audio: Decodable { let index: Int; let language: String; let tone: Double }
                let item: String
                let source: String
                let title: String
                let opening: Int64
                let audio: [Audio]
            }
            let series: String
            let episodes: [Episode]
        }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let user = env["MOONFIN_BROWSE_SEARCH_USER"], let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let data = env[fixtureKey]?.data(using: .utf8) else {
            throw XCTSkip("Run with the exact stock Jellyfin Episode track carry fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: data)
        XCTAssertEqual(stock.episodes.count, 3)
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: deviceID)
        func request(_ item: Stock.Episode) throws -> PlaybackRequest {
            let episode = MediaItem(id: item.item, name: item.title, type: "Episode", seriesID: stock.series)
            return PlaybackRequest(title: item.title, itemID: item.item, serverURL: viewer.baseURL,
                                   userID: viewer.userID, authorization: viewer.authorization, accessToken: viewer.token,
                                   usesJellyfinEDL: true, mediaSourceID: item.source, isEpisode: true,
                                   deviceID: viewer.deviceID, serverKind: .jellyfin, accountID: viewer.accountID,
                                   episodeContext: try XCTUnwrap(PlaybackEpisodeContext(item: episode)))
        }
        let first = stock.episodes[0], second = stock.episodes[1], ambiguous = stock.episodes[2]
        let originalRequest = try request(first)
        let original = NativePlayerSession(request: originalRequest)
        defer { original.stop() }
        await original.start()
        original.player.pause()
        let metadataDeadline = ContinuousClock.now + .seconds(8)
        while (!original.hasExactJellyfinEpisodeChapters || original.audioTracks.isEmpty
               || (nativeText && original.embeddedSubtitleTracks.isEmpty)) && ContinuousClock.now < metadataDeadline {
            try await Task.sleep(for: .milliseconds(120))
        }
        XCTAssertTrue(original.hasExactJellyfinEpisodeChapters)
        XCTAssertEqual(original.playbackInformation?.methodTitle, "Direct Play")
        #if os(iOS)
        XCTAssertEqual(original.playbackInformation?.container, "MOV",
                       "Stock Jellyfin offers the canonical MP4 original as MOV to this native profile.")
        let selected = try XCTUnwrap(original.audioTracks.first { $0.episodeIdentity?.language == "ja" })
        original.selectAudioTrack(selected.id)
        if nativeText {
            let spanish = try XCTUnwrap(original.embeddedSubtitleTracks.first {
                $0.episodeIdentity?.language == "es" && $0.episodeIdentity?.isForced == false
            })
            original.selectEmbeddedSubtitle(spanish.id)
        } else {
            original.selectEmbeddedSubtitle(nil)
        }
        #else
        XCTAssertTrue(["MOV", "MP4"].contains(original.playbackInformation?.container ?? ""))
        let sourceItem = try XCTUnwrap(original.player.currentItem)
        let audibleGroup = try await sourceItem.asset.loadMediaSelectionGroup(for: .audible)
        let legibleGroup = try await sourceItem.asset.loadMediaSelectionGroup(for: .legible)
        let audible = try XCTUnwrap(audibleGroup)
        let legible = try XCTUnwrap(legibleGroup)
        let japanese = try XCTUnwrap(audible.options.first {
            PlaybackEpisodeTrackIdentity(language: $0.extendedLanguageTag, title: nil)?.language == "ja"
        })
        sourceItem.select(japanese, in: audible)
        XCTAssertNotNil(original.updatedSeriesAudio(for: japanese, in: audible, viewer: viewer, data: Data()))
        XCTAssertNil(original.episodeTrackSelection.audio, "The Episodes browser keeps using its saved-series fallback.")
        let nativeCaption: AVMediaSelectionOption?
        if nativeText {
            let spanish = legible.options.filter {
                PlaybackEpisodeTrackIdentity(language: $0.extendedLanguageTag, title: nil)?.language == "es"
                    && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
            }
            XCTAssertEqual(spanish.count, 1)
            nativeCaption = try XCTUnwrap(spanish.first)
        } else {
            nativeCaption = nil
        }
        sourceItem.select(nativeCaption, in: legible)
        let action = try XCTUnwrap(original.primarySeriesSubtitleAction(nativeCaption, in: legible))
        XCTAssertNotNil(original.updatedPrimarySeriesSubtitles(for: action, viewer: viewer, data: Data()))
        #endif
        let chosen = original.directJellyfinEpisodeStepTrackSelection()
        XCTAssertEqual(chosen.audio?.language, "ja")
        if nativeText {
            guard case .track(let caption) = chosen.subtitle else { return XCTFail("Carry a verified native text identity.") }
            XCTAssertEqual(caption.language, "es")
            XCTAssertFalse(caption.isForced)
        } else {
            XCTAssertEqual(chosen.subtitle, .off)
        }
        let old = await original.retireJellyfinPlaybackForEpisodeStep()
        XCTAssertEqual(old, .stopped)

        func verify(_ entry: Stock.Episode, after previous: PlaybackRequest, carrying: PlaybackEpisodeTrackSelection,
                    language: String, expectedTone: Double) async throws -> (PlaybackRequest, PlaybackEpisodeTrackSelection) {
            var target = try request(entry)
            let loaded = await JellyfinEpisodeStepStartup.approve(carrying, from: previous, to: target, viewer: viewer)
            let approved = try XCTUnwrap(loaded)
            if nativeText && entry.item == ambiguous.item {
                #if os(tvOS)
                XCTAssertNotNil(approved.primarySubtitle, "Exact ambiguous text must start without rendering an inherited native track.")
                #else
                XCTAssertNil(approved.primarySubtitle)
                #endif
            } else {
                XCTAssertNotNil(approved.primarySubtitle)
            }
            if language == "ja" {
                XCTAssertNotNil(approved.audio)
            } else {
                XCTAssertNil(approved.audio, "Two independently indexed Japanese tracks remain ambiguous.")
            }
            target.jellyfinSeriesAudioStartup = approved.audio
            target.jellyfinSeriesPrimarySubtitleStartup = approved.primarySubtitle
            var reported: [Int64] = []
            let session = NativePlayerSession(request: target, onPosition: { reported.append($0) })
            defer { session.stop() }
            let criteria = AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: [])
            session.player.setMediaSelectionCriteria(criteria, forMediaCharacteristic: .audible)
            #if os(tvOS)
            let legibleCriteria = nativeText
                ? AVPlayerMediaSelectionCriteria(preferredLanguages: ["es"], preferredMediaCharacteristics: [])
                : criteria
            #else
            let legibleCriteria = criteria
            #endif
            session.player.setMediaSelectionCriteria(legibleCriteria, forMediaCharacteristic: .legible)
            await session.start()
            session.player.pause()
            XCTAssertEqual(reported.first, entry.opening)
            XCTAssertEqual(session.playbackInformation?.methodTitle, "Direct Play")
            XCTAssertEqual(session.remoteSubtitleTarget?.sourceID, entry.source)
            let item = try XCTUnwrap(session.player.currentItem)
            let legibleGroup = try await item.asset.loadMediaSelectionGroup(for: .legible)
            let legible = try XCTUnwrap(legibleGroup)
            XCTAssertFalse(legible.options.isEmpty)
            func verifyPrimary() {
                let option = item.currentMediaSelection.selectedMediaOption(in: legible)
                if nativeText && entry.item != ambiguous.item {
                    XCTAssertEqual(PlaybackEpisodeTrackIdentity(language: option?.extendedLanguageTag, title: nil)?.language, "es")
                    XCTAssertFalse(option?.hasMediaCharacteristic(.containsOnlyForcedSubtitles) == true)
                } else if nativeText {
                    #if os(tvOS)
                    XCTAssertNil(option, "The exact ambiguous successor must not show either inherited Spanish cue.")
                    #else
                    XCTAssertNotEqual(PlaybackEpisodeTrackIdentity(language: option?.extendedLanguageTag, title: nil)?.language, "es")
                    #endif
                } else {
                    XCTAssertNil(option)
                }
            }
            verifyPrimary()
            let tone = try await stockMovieNativeAudioFrequency(session, item: item, language: language,
                                                               platform: platform, subject: "Episode step")
            XCTAssertEqual(tone, expectedTone, accuracy: 45)
            verifyPrimary()
            XCTAssertNil(session.selectedExternalSubtitle)
            let captured = session.directJellyfinEpisodeStepTrackSelection()
            if nativeText && entry.item != ambiguous.item {
                guard case .track(let caption) = captured.subtitle else {
                    throw PlaybackFailure("The test expected the captured intrinsic subtitle.")
                }
                XCTAssertEqual(caption.language, "es")
                XCTAssertFalse(caption.isForced)
            } else {
                XCTAssertEqual(captured.subtitle, nativeText ? nil : .off)
            }
            XCTAssertEqual(captured.audio?.language, language == "ja" ? "ja" : nil)
            #if os(tvOS)
            XCTAssertNil(session.episodeTrackSelection.audio, "A signed step does not change the Episodes browser's fallback.")
            if nativeText {
                XCTAssertNil(session.episodeTrackSelection.subtitle, "Step-inherited text must stay independent of the Episodes browser.")
            }
            #endif
            #if os(iOS)
            if nativeText && entry.item == ambiguous.item {
                let competing = session.embeddedSubtitleTracks.filter { $0.episodeIdentity?.language == "es" && $0.episodeIdentity?.isForced == false }
                XCTAssertEqual(competing.count, 2)
                if let candidate = competing.first {
                    session.selectEmbeddedSubtitle(candidate.id)
                    let denied = session.directJellyfinEpisodeStepTrackSelection()
                    XCTAssertNil(denied.subtitle)
                    XCTAssertEqual(denied.audio?.language, "ja")
                }
            }
            #endif
            #if os(tvOS)
            let ambiguousPrimary = "Off"
            #else
            let ambiguousPrimary = "Automatic"
            #endif
            let primary = nativeText ? "intrinsic primary \(entry.item == ambiguous.item ? ambiguousPrimary : "Spanish")" : "primary Off"
            print("Stock \(platform) Episode step actual native PCM \(language): \(tone) Hz at original EDL \(entry.opening), \(primary).")
            let stopped = await session.retireJellyfinPlaybackForEpisodeStep()
            XCTAssertEqual(stopped, .stopped)
            return (target, captured)
        }

        let selectedTone = try XCTUnwrap(second.audio.first { $0.language == "jpn" })
        XCTAssertNotEqual(first.audio.first { $0.language == "jpn" }?.index, selectedTone.index)
        let (previous, carried) = try await verify(second, after: originalRequest, carrying: chosen,
                                                   language: "ja", expectedTone: selectedTone.tone)
        let fallback = try XCTUnwrap(ambiguous.audio.first { $0.language == (nativeText ? "jpn" : "eng") })
        _ = try await verify(ambiguous, after: previous, carrying: carried,
                             language: nativeText ? "ja" : "en", expectedTone: fallback.tone)
    }
    #endif

    #if os(iOS)
    @MainActor
    func testStockJellyfinIPhoneMovieAACDeliversTheExactNativeAudio() async throws {
        guard #available(iOS 27, *) else { throw XCTSkip("The live PCM meter requires iOS 27.") }
        try await verifyStockJellyfinMovieNativeAudio(platform: "IPHONE")
    }

    @MainActor
    func testStockJellyfinIPhoneMovieAACAndOffDeliverExactNativeAudioWithoutCaptions() async throws {
        guard #available(iOS 27, *) else { throw XCTSkip("The live PCM meter requires iOS 27.") }
        try await verifyStockJellyfinMovieNativeAudio(platform: "IPHONE", subtitlesOff: true)
    }

    @MainActor
    func testStockJellyfinIPhoneMovieAACWithTextDeliversExactNativeTracks() async throws {
        guard #available(iOS 27, *) else { throw XCTSkip("The live PCM meter requires iOS 27.") }
        try await verifyStockJellyfinMovieNativeAACWithText(platform: "IPHONE")
    }
    #elseif os(tvOS)
    @MainActor
    func testStockJellyfinAppleTVMovieAACDeliversTheExactNativeAudio() async throws {
        guard #available(tvOS 27, *) else { throw XCTSkip("The live PCM meter requires tvOS 27.") }
        try await verifyStockJellyfinMovieNativeAudio(platform: "TV")
    }

    @MainActor
    func testStockJellyfinAppleTVMovieAACAndOffDeliverExactNativeAudioWithoutCaptions() async throws {
        guard #available(tvOS 27, *) else { throw XCTSkip("The live PCM meter requires tvOS 27.") }
        try await verifyStockJellyfinMovieNativeAudio(platform: "TV", subtitlesOff: true)
    }

    @MainActor
    func testStockJellyfinAppleTVMovieAACWithTextDeliversExactNativeTracks() async throws {
        guard #available(tvOS 27, *) else { throw XCTSkip("The live PCM meter requires tvOS 27.") }
        try await verifyStockJellyfinMovieNativeAACWithText(platform: "TV")
    }
    #endif

    #if os(iOS) || os(tvOS)
    @available(iOS 27, tvOS 27, *)
    @MainActor
    private func verifyStockJellyfinMovieNativeAudio(platform: String, subtitlesOff: Bool = false) async throws {
        struct Movie: Decodable {
            let title: String
            let item: String
            let source: String
            let track: Int
            let defaultTone: Double
            let selectedTone: Double
            let startTicks: Int64
        }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let user = env["MOONFIN_BROWSE_SEARCH_USER"], let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let data = env["MOONFIN_\(platform)_MOVIE_AAC"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the exact stock Jellyfin Movie AAC fixture.")
        }
        let movie = try XCTUnwrap(JSONDecoder().decode([Movie].self, from: data).first)
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: "fixture-native-movie-aac")
        let details = try await MediaServer(session: viewer).item(movie.item)
        let source = try XCTUnwrap(details.mediaSources?.first { $0.id == movie.source })
        let track = try XCTUnwrap(source.mediaInformation?.tracks.first { $0.id == movie.track })
        let expected = try XCTUnwrap(JellyfinMovieNativeAudio(track))
        XCTAssertEqual(expected.identity.language, "ja")
        var request = PlaybackRequest(title: movie.title, itemID: movie.item, serverURL: address,
                                      userID: viewer.userID, authorization: viewer.authorization, accessToken: viewer.token,
                                      usesJellyfinEDL: true, mediaSourceID: movie.source, deviceID: viewer.deviceID,
                                      serverKind: .jellyfin, accountID: viewer.accountID, isMovie: true)
        let english = AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: [])
        func selectedOption(_ item: AVPlayerItem, _ characteristic: AVMediaCharacteristic) async throws -> AVMediaSelectionOption {
            let loaded = try await item.asset.loadMediaSelectionGroup(for: characteristic)
            return try XCTUnwrap(item.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(loaded)))
        }

        let automatic = NativePlayerSession(request: request)
        defer { automatic.stop() }
        automatic.player.setMediaSelectionCriteria(english, forMediaCharacteristic: .legible)
        await automatic.start()
        automatic.player.pause()
        let defaultItem = try XCTUnwrap(automatic.player.currentItem)
        let defaultAudio = try await selectedOption(defaultItem, .audible)
        let defaultSubtitle = try await selectedOption(defaultItem, .legible)
        XCTAssertEqual(PlaybackEpisodeTrackIdentity(language: defaultAudio.extendedLanguageTag, title: nil)?.language, "en")
        let originalTone = try await stockMovieNativeAudioFrequency(automatic, item: defaultItem, language: "en", platform: platform)
        XCTAssertEqual(originalTone, movie.defaultTone, accuracy: 65)
        let originalFileTone = try await NativeEpisodeAudioMeter().decodeSelectedPart(
            of: defaultItem, language: "en", time: Double(movie.startTicks) / 10_000_000
        )
        XCTAssertEqual(originalFileTone, movie.defaultTone, accuracy: 35)
        await automatic.stopAndWaitForReporting()

        var selection = PlaybackTrackSelection()
        selection.changeSource(to: movie.source)
        selection.audioIndex = movie.track
        selection.jellyfinMovieNativeAudio = expected
        if subtitlesOff {
            selection.subtitles = .off
            selection.prefersNativeJellyfinMovieSubtitleOff = true
        }
        request.trackSelection = selection
        var ticks: [Int64] = []
        let explicit = NativePlayerSession(request: request, onPosition: { ticks.append($0) })
        defer { explicit.stop() }
        explicit.player.setMediaSelectionCriteria(english, forMediaCharacteristic: .legible)
        await explicit.start()
        explicit.player.pause()
        XCTAssertEqual(ticks.first, movie.startTicks)
        XCTAssertEqual(explicit.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(explicit.remoteSubtitleTarget?.sourceID, movie.source)
        XCTAssertEqual(explicit.player.appliesMediaSelectionCriteriaAutomatically, !subtitlesOff)
        let item = try XCTUnwrap(explicit.player.currentItem)
        let audio = try await selectedOption(item, .audible)
        let legible = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let subtitleGroup = try XCTUnwrap(legible)
        let subtitle = item.currentMediaSelection.selectedMediaOption(in: subtitleGroup)
        let nativeMatch = await NativeMediaTracks.matchingEpisodeTrack(expected.identity, kind: .audible, in: item.asset)
        XCTAssertEqual(audio, try XCTUnwrap(nativeMatch).option)
        if subtitlesOff {
            XCTAssertNil(subtitle, "An available forced subtitle must stay deselected on the exact original.")
        } else {
            XCTAssertEqual(subtitle?.displayName, defaultSubtitle.displayName)
            XCTAssertEqual(subtitle?.extendedLanguageTag, defaultSubtitle.extendedLanguageTag)
        }
        XCTAssertNil(explicit.selectedExternalSubtitle)
        let selectedTone = try await stockMovieNativeAudioFrequency(explicit, item: item, language: "ja", platform: platform)
        XCTAssertEqual(selectedTone, movie.selectedTone, accuracy: 65)
        XCTAssertGreaterThan(selectedTone, originalTone + 250)
        let selectedFileTone = try await NativeEpisodeAudioMeter().decodeSelectedPart(
            of: item, language: "ja", time: Double(movie.startTicks) / 10_000_000
        )
        XCTAssertEqual(selectedFileTone, movie.selectedTone, accuracy: 35)
        let stillSelected = try await selectedOption(item, .audible)
        XCTAssertEqual(stillSelected, audio)
        if subtitlesOff {
            XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: subtitleGroup))
            XCTAssertNil(explicit.selectedExternalSubtitle)
            print("Stock \(platform) Movie forced subtitle stayed Off after the live PCM clock advanced.")
        }
        print("Stock \(platform) Movie actual native PCM: Automatic \(originalTone) Hz and explicit Japanese \(selectedTone) Hz.")
        await explicit.stopAndWaitForReporting()
    }
    @available(iOS 27, tvOS 27, *)
    @MainActor
    private func stockMovieNativeAudioFrequency(_ session: NativePlayerSession, item: AVPlayerItem,
                                                language: String, platform: String, subject: String = "Movie") async throws -> Double {
        let meter = NativeEpisodeAudioMeter()
        try await meter.observe(item, language: language)
        session.player.play()
        let start = item.currentTime().seconds
        let deadline = ContinuousClock.now + .seconds(6)
        var estimates: [Double] = []
        while estimates.count < 8, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(175))
            let frequency = meter.frequency
            if frequency > 0 { estimates.append(frequency) }
        }
        session.player.pause()
        XCTAssertGreaterThan(item.currentTime().seconds, start + 0.5)
        XCTAssertEqual(estimates.count, 8)
        print("Stock \(platform) \(subject) \(language) live PCM measurements: \(estimates) Hz.")
        return try XCTUnwrap(estimates.sorted().dropFirst(estimates.count / 2).first)
    }

    @available(iOS 27, tvOS 27, *)
    @MainActor
    private func verifyStockJellyfinMovieNativeAACWithText(platform: String) async throws {
        struct Movie: Decodable {
            let title: String
            let item: String
            let source: String
            let track: Int
            let captionTrack: Int
            let cue: String
            let textFormat: String
            let variant: String
            let selectedTone: Double
            let startTicks: Int64
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let user = env["MOONFIN_BROWSE_SEARCH_USER"], let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let fixture = env["MOONFIN_\(platform)_MOVIE_AAC"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the exact stock Jellyfin Movie AAC plus text fixture.")
        }
        let movies = try JSONDecoder().decode([Movie].self, from: fixture).filter { $0.variant == "direct" }
        XCTAssertEqual(Set(movies.map(\.textFormat)), ["embedded", "subrip"])
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: "fixture-native-movie-aac-text")
        for movie in movies {
            let details = try await MediaServer(session: viewer).item(movie.item)
            let source = try XCTUnwrap(details.mediaSources?.first { $0.id == movie.source })
            let audio = try XCTUnwrap(source.mediaInformation?.tracks.first { $0.kind == .audio && $0.id == movie.track })
            let expectedAudio = try XCTUnwrap(JellyfinMovieNativeAudio(audio))
            let external = movie.textFormat == "subrip"
            var selection = PlaybackTrackSelection()
            selection.changeSource(to: movie.source)
            selection.audioIndex = movie.track
            selection.subtitles = .track(movie.captionTrack)
            selection.jellyfinMovieNativeAudio = expectedAudio
            if external {
                selection.jellyfinExternalSubRip = try XCTUnwrap(source.subtitleStreams?.tracks.first { $0.id == movie.captionTrack })
            } else {
                let caption = try XCTUnwrap(source.mediaInformation?.tracks.first { $0.kind == .subtitle && $0.id == movie.captionTrack })
                selection.jellyfinMovieEmbeddedText = try XCTUnwrap(JellyfinMovieEmbeddedText(caption))
            }

            var request = PlaybackRequest(title: movie.title, itemID: movie.item, serverURL: address,
                                          userID: viewer.userID, authorization: viewer.authorization, accessToken: viewer.token,
                                          usesJellyfinEDL: true, mediaSourceID: movie.source, deviceID: viewer.deviceID,
                                          serverKind: .jellyfin, accountID: viewer.accountID, isMovie: true)
            request.trackSelection = selection
            var reported: [(ticks: Int64, cue: String?)] = []
            weak var observed: NativePlayerSession?
            let session = NativePlayerSession(request: request, onPosition: { reported.append(($0, observed?.subtitleText)) })
            observed = session
            defer { session.stop() }
            let english = AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: [])
            session.player.setMediaSelectionCriteria(english, forMediaCharacteristic: .legible)
            await session.start()
            session.player.pause()
            XCTAssertEqual(session.playbackInformation?.methodTitle, "Direct Play", movie.textFormat)
            XCTAssertEqual(session.remoteSubtitleTarget?.sourceID, movie.source)
            XCTAssertFalse(session.player.appliesMediaSelectionCriteriaAutomatically)
            let first = try XCTUnwrap(reported.first)
            XCTAssertEqual(first.ticks, movie.startTicks)
            let item = try XCTUnwrap(session.player.currentItem)
            let legible = try await item.asset.loadMediaSelectionGroup(for: .legible)
            let legibleGroup = try XCTUnwrap(legible)
            let audible = await NativeMediaTracks.matchingEpisodeTrack(expectedAudio.identity, kind: .audible, in: item.asset)
            let audibleMatch = try XCTUnwrap(audible)
            if external {
                XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: legibleGroup))
                XCTAssertEqual(session.selectedExternalSubtitle, movie.captionTrack)
                XCTAssertEqual(first.cue, movie.cue)
                XCTAssertFalse(session.secondarySubtitleTracks.contains { $0.id == movie.captionTrack })
            } else {
                let identity = try XCTUnwrap(selection.jellyfinMovieEmbeddedText?.identity)
                let caption = await NativeMediaTracks.matchingEpisodeTrack(identity, kind: .legible, in: item.asset)
                XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: legibleGroup), try XCTUnwrap(caption).option)
                XCTAssertNil(session.selectedExternalSubtitle)
            }
            let before = item.currentMediaSelection.selectedMediaOption(in: legibleGroup)
            XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: audibleMatch.group), audibleMatch.option)
            let tone = try await stockMovieNativeAudioFrequency(session, item: item, language: "ja", platform: platform)
            XCTAssertEqual(tone, movie.selectedTone, accuracy: 65)
            XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: audibleMatch.group), audibleMatch.option)
            XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: legibleGroup), before)
            if external { XCTAssertEqual(session.subtitleText, movie.cue) }
            print("Stock \(platform) Movie \(movie.textFormat) exact AAC and text at \(movie.startTicks) ticks; live PCM \(tone) Hz.")
            await session.stopAndWaitForReporting()
        }
    }

    #endif

    #if os(iOS)
    @MainActor
    func testStockJellyfinAlternateMovieAACUsesExactOriginalEdition() async throws {
        guard #available(iOS 27, *) else { throw XCTSkip("The live PCM meter requires iOS 27.") }
        try await verifyStockJellyfinAlternateMovieAAC(platform: "IPHONE")
    }
    #elseif os(tvOS)
    @MainActor
    func testStockJellyfinAppleTVAlternateMovieAACUsesExactOriginalEdition() async throws {
        guard #available(tvOS 27, *) else { throw XCTSkip("The live PCM meter requires tvOS 27.") }
        try await verifyStockJellyfinAlternateMovieAAC(platform: "TV")
    }
    #endif

    #if os(iOS) || os(tvOS)
    @available(iOS 27, tvOS 27, *)
    @MainActor
    private func verifyStockJellyfinAlternateMovieAAC(platform: String) async throws {
        struct Stock: Decodable {
            struct Edition: Decodable {
                let source: String
                let audio: Int
                let tones: [Double]
                let startTicks: Int64
            }
            let title: String
            let root: String
            let editions: [Edition]
        }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let user = env["MOONFIN_BROWSE_SEARCH_USER"], let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let data = env["MOONFIN_\(platform)_ALTERNATE_AAC"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the exact stock Jellyfin alternate-edition AAC fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: data)
        XCTAssertEqual(stock.editions.count, 3)
        let primary = stock.editions[0]
        let alternate = stock.editions[1]
        XCTAssertEqual(primary.source, stock.root)
        XCTAssertNotEqual(alternate.source, stock.root)
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: "fixture-alternate-movie-aac")
        let root = try await MediaServer(session: viewer).item(stock.root)
        let source = try XCTUnwrap(root.mediaSources?.first { $0.id == alternate.source })
        let audio = try XCTUnwrap(source.mediaInformation?.tracks.first { $0.kind == .audio && $0.id == alternate.audio })
        let selected = try XCTUnwrap(JellyfinMovieNativeAudio(audio))

        var selection = PlaybackTrackSelection()
        selection.changeSource(to: alternate.source)
        selection.audioIndex = alternate.audio
        selection.jellyfinMovieNativeAudio = selected
        selection.jellyfinAlternateMovieTracksParentID = stock.root
        var request = PlaybackRequest(title: stock.title, itemID: stock.root, serverURL: address,
                                      userID: viewer.userID, authorization: viewer.authorization, accessToken: viewer.token,
                                      usesJellyfinEDL: true, mediaSourceID: alternate.source, deviceID: viewer.deviceID,
                                      serverKind: .jellyfin, accountID: viewer.accountID, isMovie: true)
        request.trackSelection = selection
        var opening: [Int64] = []
        let session = NativePlayerSession(request: request, onPosition: { opening.append($0) })
        defer { session.stop() }
        let automaticEnglish = AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: [])
        session.player.setMediaSelectionCriteria(automaticEnglish, forMediaCharacteristic: .legible)
        await session.start()
        session.player.pause()
        XCTAssertEqual(opening.first, alternate.startTicks)
        XCTAssertEqual(session.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(session.remoteSubtitleTarget?.sourceID, alternate.source)
        XCTAssertTrue(session.player.appliesMediaSelectionCriteriaAutomatically)

        let item = try XCTUnwrap(session.player.currentItem)
        let streamed = try XCTUnwrap(item.asset as? AVURLAsset)
        XCTAssertEqual(streamed.url.path(), "/Videos/\(stock.root)/stream")
        let query = try XCTUnwrap(URLComponents(url: streamed.url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.filter { $0.name.caseInsensitiveCompare("MediaSourceId") == .orderedSame }.map(\.value),
                       [alternate.source])
        XCTAssertEqual(query.first { $0.name == "Static" }?.value, "true")
        let matched = await NativeMediaTracks.matchingEpisodeTrack(selected.identity, kind: .audible, in: item.asset)
        let exact = try XCTUnwrap(matched)
        let legible = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let captions = try XCTUnwrap(legible)
        let caption = try XCTUnwrap(item.currentMediaSelection.selectedMediaOption(in: captions))
        XCTAssertEqual(PlaybackEpisodeTrackIdentity(language: caption.extendedLanguageTag, title: nil)?.language, "en")
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: exact.group), exact.option)
        let tone = try await stockMovieNativeAudioFrequency(session, item: item, language: "ja", platform: platform)
        let requestedTone = try XCTUnwrap(alternate.tones.last)
        let siblingTone = try XCTUnwrap(primary.tones.last)
        XCTAssertEqual(tone, requestedTone, accuracy: 65)
        XCTAssertGreaterThan(abs(tone - siblingTone), 150)
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: exact.group), exact.option)
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: captions), caption)
        print("Stock \(platform) alternate original EDL \(alternate.startTicks), actual AAC \(tone) Hz, Automatic English caption.")
        await session.stopAndWaitForReporting()
    }
    #endif

    #if os(iOS)
    @MainActor
    func testStockJellyfinIPhoneAlternateAACPreservesExactCaptionChoices() async throws {
        guard #available(iOS 27, *) else { throw XCTSkip("The live PCM meter requires iOS 27.") }
        try await verifyStockJellyfinAlternateAACCaptionChoices(platform: "IPHONE")
    }

    @MainActor
    func testStockJellyfinIPhoneAlternateAutomaticAudioPreservesExactCaptionChoices() async throws {
        guard #available(iOS 27, *) else { throw XCTSkip("The live PCM meter requires iOS 27.") }
        try await verifyStockJellyfinAlternateAACCaptionChoices(platform: "IPHONE", automaticAudio: true)
    }
    #elseif os(tvOS)
    @MainActor
    func testStockJellyfinAppleTVAlternateAACPreservesExactCaptionChoices() async throws {
        guard #available(tvOS 27, *) else { throw XCTSkip("The live PCM meter requires tvOS 27.") }
        try await verifyStockJellyfinAlternateAACCaptionChoices(platform: "TV")
    }

    @MainActor
    func testStockJellyfinAppleTVAlternateAutomaticAudioPreservesExactCaptionChoices() async throws {
        guard #available(tvOS 27, *) else { throw XCTSkip("The live PCM meter requires tvOS 27.") }
        try await verifyStockJellyfinAlternateAACCaptionChoices(platform: "TV", automaticAudio: true)
    }
    #endif

    #if os(iOS) || os(tvOS)
    @available(iOS 27, tvOS 27, *)
    @MainActor
    private func verifyStockJellyfinAlternateAACCaptionChoices(platform: String, automaticAudio: Bool = false) async throws {
        struct Stock: Decodable {
            struct Edition: Decodable {
                let source: String
                let audio: Int
                let automaticAudio: Int?
                let tones: [Double]
                let startTicks: Int64
                let embeddedIndex: Int
                let sidecarIndex: Int
                let sidecarCue: String
            }
            let title: String
            let root: String
            let editions: [Edition]
        }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_BROWSE_SEARCH_KEY"], let user = env["MOONFIN_BROWSE_SEARCH_USER"],
              let password = env["MOONFIN_BROWSE_SEARCH_PASSWORD"],
              let data = env["MOONFIN_\(platform)_ALTERNATE_AAC"]?.data(using: .utf8) else {
            throw XCTSkip("Run with the stock grouped alternate AAC caption fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: data)
        XCTAssertEqual(stock.editions.count, 3)
        let primary = stock.editions[0]
        let alternate = stock.editions[1]
        XCTAssertEqual(primary.sidecarIndex, alternate.sidecarIndex, "The sibling must present the same provider index.")
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: "fixture-alternate-movie-aac-text")
        let root = try await MediaServer(session: viewer).item(stock.root)
        let source = try XCTUnwrap(root.mediaSources?.first { $0.id == alternate.source })
        let expectedAudioIndex = automaticAudio ? try XCTUnwrap(alternate.automaticAudio) : alternate.audio
        let audio = try XCTUnwrap(source.mediaInformation?.tracks.first { $0.kind == .audio && $0.id == expectedAudioIndex })
        let language = automaticAudio ? "en" : "ja"
        let expectedAudio = try XCTUnwrap(JellyfinMovieNativeAudio(audio))
        let embeddedTrack = try XCTUnwrap(source.mediaInformation?.tracks.first { $0.id == alternate.embeddedIndex })
        let embedded = try XCTUnwrap(JellyfinMovieEmbeddedText(embeddedTrack))
        let sidecar = try XCTUnwrap(source.subtitleStreams?.tracks.first { $0.id == alternate.sidecarIndex })
        XCTAssertTrue(sidecar.isJellyfinExternalSubRip)

        var base = PlaybackTrackSelection()
        base.changeSource(to: alternate.source)
        if !automaticAudio {
            base.audioIndex = alternate.audio
            base.jellyfinMovieNativeAudio = expectedAudio
        }
        base.jellyfinAlternateMovieTracksParentID = stock.root

        func playbackRequest(_ selection: PlaybackTrackSelection) -> PlaybackRequest {
            var request = PlaybackRequest(title: stock.title, itemID: stock.root, serverURL: address,
                                          userID: viewer.userID, authorization: viewer.authorization, accessToken: viewer.token,
                                          usesJellyfinEDL: true, mediaSourceID: alternate.source, deviceID: viewer.deviceID,
                                          serverKind: .jellyfin, accountID: viewer.accountID, isMovie: true)
            request.trackSelection = selection
            return request
        }

        for mode in ["off", "embedded", "subrip"] {
            var selection = base
            switch mode {
            case "embedded":
                selection.subtitles = .track(embedded.index)
                selection.jellyfinMovieEmbeddedText = embedded
            case "subrip":
                selection.subtitles = .track(sidecar.id)
                selection.jellyfinExternalSubRip = sidecar
            default:
                selection.subtitles = .off
                selection.prefersNativeJellyfinMovieSubtitleOff = true
            }
            var reports: [(Int64, String?)] = []
            weak var observed: NativePlayerSession?
            let session = NativePlayerSession(request: playbackRequest(selection), onPosition: {
                reports.append(($0, observed?.subtitleText))
            })
            observed = session
            defer { session.stop() }
            session.player.setMediaSelectionCriteria(
                AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: []),
                forMediaCharacteristic: .legible
            )
            if automaticAudio {
                let automaticCriteria = AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: [])
                session.player.setMediaSelectionCriteria(automaticCriteria, forMediaCharacteristic: .audible)
            }
            await session.start()
            session.player.pause()
            let opening = try XCTUnwrap(reports.first)
            XCTAssertEqual(opening.0, alternate.startTicks, mode)
            XCTAssertEqual(session.playbackInformation?.methodTitle, "Direct Play", mode)
            XCTAssertEqual(session.remoteSubtitleTarget?.sourceID, alternate.source)
            XCTAssertFalse(session.player.appliesMediaSelectionCriteriaAutomatically)
            let item = try XCTUnwrap(session.player.currentItem)
            let audioMatch = await NativeMediaTracks.matchingEpisodeTrack(expectedAudio.identity, kind: .audible, in: item.asset)
            let audible = try XCTUnwrap(audioMatch)
            let legibleGroup = try await item.asset.loadMediaSelectionGroup(for: .legible)
            let legible = try XCTUnwrap(legibleGroup)
            let caption = item.currentMediaSelection.selectedMediaOption(in: legible)
            XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: audible.group), audible.option)
            if mode == "embedded" {
                let match = await NativeMediaTracks.matchingEpisodeTrack(embedded.identity, kind: .legible, in: item.asset)
                XCTAssertEqual(caption, try XCTUnwrap(match).option)
            } else {
                XCTAssertNil(caption, mode)
            }
            if mode == "subrip" {
                XCTAssertEqual(session.selectedExternalSubtitle, sidecar.id)
                XCTAssertEqual(opening.1, alternate.sidecarCue)
                XCTAssertFalse(session.secondarySubtitleTracks.contains { $0.id == sidecar.id })
            } else {
                XCTAssertNil(session.selectedExternalSubtitle)
            }
            let tone = try await stockMovieNativeAudioFrequency(session, item: item, language: language, platform: platform)
            let expectedTone = automaticAudio ? alternate.tones.first : alternate.tones.last
            let decoyTone = automaticAudio ? alternate.tones.last : primary.tones.last
            XCTAssertEqual(tone, try XCTUnwrap(expectedTone), accuracy: 65)
            XCTAssertGreaterThan(abs(tone - (try XCTUnwrap(decoyTone))), 150)
            XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: legible), caption)
            if mode == "subrip" { XCTAssertEqual(session.subtitleText, alternate.sidecarCue) }
            print("Stock \(platform) alternate \(mode) EDL \(alternate.startTicks) and native AAC \(tone) Hz.")
            await session.stopAndWaitForReporting()
        }

        if platform == "IPHONE" {
            struct Receipt: Decodable {
                struct Entry: Decodable { let event: String; let item: String; let authorized: Bool; let status: Int }
                let events: [Entry]
            }
            func events() async throws -> [Receipt.Entry] {
                var request = URLRequest(url: address.appending(path: "fixture/state"))
                request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
                let (data, response) = try await URLSession.shared.data(for: request)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                return try JSONDecoder().decode(Receipt.self, from: data).events
            }
            let sibling = try XCTUnwrap(root.mediaSources?.first { $0.id == primary.source })
            let siblingSidecar = try XCTUnwrap(sibling.subtitleStreams?.tracks.first { $0.id == sidecar.id })
            XCTAssertNotEqual(siblingSidecar, sidecar)
            var wrongCaption = base
            wrongCaption.subtitles = .track(sidecar.id)
            wrongCaption.jellyfinExternalSubRip = siblingSidecar
            let refusal = NativePlayerSession(request: playbackRequest(wrongCaption))
            defer { refusal.stop() }
            let checkpoint = try await events().count
            await refusal.start()
            XCTAssertNil(refusal.player.currentItem)
            XCTAssertEqual(refusal.prompt, .playback("The selected subtitle is unavailable.", canTranscode: false))
            let attempted = try await events().dropFirst(checkpoint)
            XCTAssertEqual(attempted.map(\.event), ["editionApproval"])
            XCTAssertTrue(attempted.allSatisfy { $0.authorized && $0.status == 200 && $0.item == stock.root })

            if automaticAudio {
                struct TestEditError: LocalizedError {
                    var errorDescription: String? { "The alternate edition edit list is unavailable." }
                }
                var off = base
                off.subtitles = .off
                off.prefersNativeJellyfinMovieSubtitleOff = true
                var positions: [Int64] = []
                let continuePlayback = NativePlayerSession(
                    request: playbackRequest(off), onPosition: { positions.append($0) },
                    editLoader: { _, stream in
                        XCTAssertEqual(stream.sourceID, alternate.source)
                        XCTAssertEqual(stream.method, "DirectPlay")
                        throw TestEditError()
                    }
                )
                defer { continuePlayback.stop() }
                await continuePlayback.start()
                XCTAssertEqual(continuePlayback.prompt, .edit("The alternate edition edit list is unavailable."))
                XCTAssertTrue(positions.isEmpty)
                XCTAssertNil(continuePlayback.player.currentItem)
                await continuePlayback.playWithoutEdits()
                continuePlayback.player.pause()
                XCTAssertNil(continuePlayback.prompt)
                XCTAssertEqual(positions.first, 0)
                XCTAssertEqual(continuePlayback.remoteSubtitleTarget?.sourceID, alternate.source)
                let original = try XCTUnwrap(continuePlayback.player.currentItem)
                let legible = try await original.asset.loadMediaSelectionGroup(for: .legible)
                XCTAssertNil(original.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(legible)))
                XCTAssertFalse(continuePlayback.player.appliesMediaSelectionCriteriaAutomatically)
                print("Stock iPhone alternate Off survived the deliberate Play Without Edits choice.")
                await continuePlayback.stopAndWaitForReporting()
            }
        }
    }
    #endif

    #if os(tvOS)
    func testTVAlternateChapterPreviewsRequireExactAuthorizedEdition() async throws {
        let base = try XCTUnwrap(URL(string: "https://media.example.test/jellyfin"))
        let authorization = "MediaBrowser Token=\"fixture-viewer\""
        let client = PlaybackNavigationClient(baseURL: base, authorization: authorization, userID: "viewer",
                                              itemID: "root", sourceID: "alternate", serverKind: .jellyfin)
        func model(_ id: String, sources: String, chapters: String) throws -> MediaItem {
            try JSONDecoder().decode(MediaItem.self, from: Data("""
            {"Id":"\(id)","Name":"Edition","Type":"Movie","MediaSources":[\(sources)],"Chapters":[\(chapters)]}
            """.utf8))
        }
        let root = try model("root", sources: #"{"Id":"root"},{"Id":"alternate"},{"Id":"sibling"}"#,
                             chapters: #"{"Name":"Root card","StartPositionTicks":0,"ImageTag":"root-tag"}"#)
        let alternate = try model("alternate", sources: #"{"Id":"alternate"}"#, chapters: """
        {"Name":"Tagged alternate","StartPositionTicks":170000000,"ImageTag":"alternate-tag"},
        {"Name":"Untagged alternate","StartPositionTicks":290000000}
        """)
        let sibling = try model("sibling", sources: #"{"Id":"sibling"}"#,
                                chapters: #"{"Name":"Sibling card","StartPositionTicks":170000000,"ImageTag":"sibling-tag"}"#)
        var reads: [String] = []
        let chapters = await client.loadTVAlternateEditionChapters { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), authorization)
            XCTAssertEqual(url.host, base.host)
            XCTAssertTrue(url.path.hasPrefix("/jellyfin/Users/viewer/Items/"))
            reads.append(url.lastPathComponent)
            return url.lastPathComponent == "root" ? root : alternate
        }
        XCTAssertEqual(reads, ["root", "alternate"])
        XCTAssertEqual(chapters.map(\.title), ["Tagged alternate", "Untagged alternate"])
        XCTAssertEqual(chapters.map(\.imageTag), ["alternate-tag", nil])
        let picture = PlaybackChapterArtwork(index: 0, start: 17, tag: "alternate-tag")
        let request = try XCTUnwrap(client.chapterArtworkRequest(picture, alternateEditionID: chapters[0].verifiedArtworkItemID))
        XCTAssertEqual(request.url?.path, "/jellyfin/Items/alternate/Images/Chapter/0")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), authorization)
        XCTAssertEqual(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "tag" })?.value, "alternate-tag")
        XCTAssertNil(client.chapterArtworkRequest(picture))
        XCTAssertNil(client.chapterArtworkRequest(picture, alternateEditionID: "sibling"))

        let mismatched = await client.loadTVAlternateEditionChapters { request in
            request.url?.lastPathComponent == "root" ? root : sibling
        }
        XCTAssertTrue(mismatched.isEmpty)
        let denied = await client.loadTVAlternateEditionChapters { request in
            if request.url?.lastPathComponent == "root" { return root }
            throw MediaServerError.http(403)
        }
        XCTAssertTrue(denied.isEmpty)
        let outsideGroup = try model("root", sources: #"{"Id":"root"},{"Id":"sibling"}"#, chapters: "")
        let absent = await client.loadTVAlternateEditionChapters { request in
            XCTAssertEqual(request.url?.lastPathComponent, "root", "No unapproved alternate request.")
            return outsideGroup
        }
        XCTAssertTrue(absent.isEmpty)

        var playback = PlaybackRequest(title: "Edition", itemID: "root", serverURL: base, userID: "viewer",
                                       authorization: authorization, accessToken: "fixture-viewer", usesJellyfinEDL: true,
                                       mediaSourceID: "alternate", serverKind: .jellyfin)
        playback.isMovie = true
        func stream(_ path: String, source: String = "alternate", method: String = "DirectPlay",
                    usesEncoder: Bool = false) throws -> PlaybackServer.Stream {
            let url = try XCTUnwrap(URL(string: base.absoluteString + path))
            return .init(url: url, sourceID: source, sessionID: "play-session", liveStreamID: nil,
                         runtime: 35, method: method, usesServerEncoder: usesEncoder)
        }
        let exactDirect = try stream("/Videos/root/stream?Static=true&MediaSourceId=alternate&PlaySessionId=play-session")
        let exactHLS = try stream("/videos/root/master.m3u8?MediaSourceId=alternate&PlaySessionId=play-session",
                                  method: "Transcode", usesEncoder: true)
        XCTAssertTrue(PlaybackNavigationClient.matchesTVAlternateChapterStream(exactDirect, request: playback))
        XCTAssertTrue(PlaybackNavigationClient.matchesTVAlternateChapterStream(exactHLS, request: playback))
        let wrongRoute = try stream("/Videos/sibling/stream?Static=true&MediaSourceId=alternate&PlaySessionId=play-session")
        let wrongSource = try stream("/Videos/root/stream?Static=true&MediaSourceId=sibling&PlaySessionId=play-session")
        let wrongSession = try stream("/Videos/root/stream?Static=true&MediaSourceId=alternate&PlaySessionId=old-session")
        let ambiguous = try stream("/Videos/root/stream?Static=true&MediaSourceId=alternate&mediaSourceId=sibling&PlaySessionId=play-session")
        for stream in [wrongRoute, wrongSource, wrongSession, ambiguous] {
            XCTAssertFalse(PlaybackNavigationClient.matchesTVAlternateChapterStream(stream, request: playback))
        }
        playback.mediaSourceID = nil
        XCTAssertFalse(PlaybackNavigationClient.matchesTVAlternateChapterStream(exactDirect, request: playback))
    }
    #endif

    func testNamedChaptersRequireVerifiedEditionWithoutChangingNavigationFallback() throws {
        let data = Data("""
        {
          "Id": "main",
          "Chapters": [{"Name": "First edition", "StartPositionTicks": 0, "ImageTag": "canonical-tag"}],
          "MediaSources": [
            {"Id": "main"},
            {"Id": "withChapters", "Chapters": [{"Name": "Its own chapter", "StartPositionTicks": 50000000}]},
            {"Id": "withoutChapters"}
          ]
        }
        """.utf8)

        let canonical = try PlaybackNavigationMetadata.decodeItem(data, sourceID: "main", runtime: 120, jellyfinArtworkItemID: "main")
        XCTAssertEqual(canonical.verifiedChapterSourceID, "main")
        XCTAssertEqual(canonical.chapters.map(\.title), ["First edition"])
        XCTAssertEqual(canonical.chapterArtwork, [.init(index: 0, start: 0, tag: "canonical-tag")])

        let explicit = try PlaybackNavigationMetadata.decodeItem(data, sourceID: "WITHCHAPTERS", runtime: 120, jellyfinArtworkItemID: "main")
        XCTAssertEqual(explicit.verifiedChapterSourceID, "withChapters")
        XCTAssertEqual(explicit.chapters.map(\.title), ["Its own chapter"])
        XCTAssertTrue(explicit.chapterArtwork.isEmpty)

        for uncertainSource in ["withoutChapters", "a missing source", nil] {
            let navigation = try PlaybackNavigationMetadata.decodeItem(data, sourceID: uncertainSource, runtime: 120, jellyfinArtworkItemID: "main")
            XCTAssertNil(navigation.verifiedChapterSourceID)
            XCTAssertTrue(navigation.chapterArtwork.isEmpty)
            XCTAssertEqual(navigation.chapters.map(\.title), ["First edition"])
        }
    }

    // test/playback/playback_info_sections_test.dart
    func testEncodedTranscodingReasonsAreDeduplicatedAndStreamCredentialsAreExcluded() throws {
        let url = try XCTUnwrap(URL(string: "https://media.example.net/emby/master.m3u8?transcodereasons=VideoCodecNotSupported%2CAudioCodecNotSupported%2Caudiocodecnotsupported&VideoCodec=h264&AudioCodec=aac&VideoBitrate=3808000&api_key=probe-secret"))
        let information = PlaybackInformation(method: "Transcode", streamURL: url)
        XCTAssertEqual(information.methodTitle, "Transcoding")
        XCTAssertEqual(information.transcodeReasons, ["Video codec is unsupported", "Audio codec is unsupported"])
        XCTAssertEqual(information.output?.videoCodec, "H.264")
        XCTAssertEqual(information.output?.audioCodec, "AAC")
        XCTAssertEqual(information.output?.videoBitRate, 3_808_000)
        XCTAssertFalse(String(describing: information).contains("probe-secret"))
        XCTAssertFalse(String(describing: information).contains("media.example.net"))
    }

    // Jellyfin 12.4 only binds TranscodingInfo to a device, so this presentation uses the installed route.
    func testJellyfinPreparedRouteDoesNotClaimEncodingFromOfferedCodecsOrReasons() throws {
        let information = try preparedInformation(
            query: "VideoCodec=h264,hevc&AudioCodec=eac3,aac&VideoBitrate=3808000&TranscodeReasons=ContainerNotSupported&api_key=fixture-private"
        )
        XCTAssertEqual(information.displayedMethod(for: .jellyfin), "Server Stream")
        XCTAssertEqual(information.output?.videoCodec, "H.264, HEVC")
        XCTAssertEqual(information.output?.audioCodec, "Dolby Digital Plus, AAC")
        XCTAssertEqual(information.output?.videoBitRate, 3_808_000)
        XCTAssertEqual(information.transcodeReasons, ["Container is unsupported"])
        XCTAssertFalse(String(describing: information).contains("fixture-private"))
    }

    func testJellyfinKeepsKnownDirectMethodsAndOtherProvidersUnchanged() throws {
        for (rawMethod, expected) in [("DirectPlay", "Direct Play"), ("DirectStream", "Direct Stream")] {
            let information = PlaybackInformation(method: rawMethod)
            XCTAssertEqual(information.displayedMethod(for: .jellyfin), expected)
            XCTAssertNil(information.output)
        }
        let prepared = try preparedInformation(query: "VideoCodec=h264&AudioCodec=aac")
        let unaffectedProviders: [ServerKind?] = [.emby, .plex, nil]
        for provider in unaffectedProviders {
            XCTAssertEqual(prepared.displayedMethod(for: provider), "Transcoding")
        }
    }

    func testStockJellyfinLiveSourceShowsUnindexedAudioAndVideoAsSourceMetadata() throws {
        let tracks = #"""
        [{"Type":"Video","Index":-1,"Codec":"h264","Width":320,"Height":240},
         {"Type":"Audio","Index":-1,"Codec":"aac","Channels":1},
         {"Type":"Audio","Index":-1,"Codec":"ac3","Channels":6},
         {"Type":"Audio","Index":-2,"Codec":"dts"},
         {"Type":"Subtitle","Index":-1,"Codec":"srt"}]
        """#
        let url = try XCTUnwrap(URL(string: "https://jellyfin.example.invalid/Videos/channel/master.m3u8"
                                      + "?MediaSourceId=tuner-source&PlaySessionId=live-play&VideoCodec=h264&AudioCodec=aac"))
        for hasOpenedTuner in [true, false] {
            let tuner = hasOpenedTuner ? #","LiveStreamId":"live-tuner""# : ""
            let body = #"{"Container":"ts","IsInfiniteStream":true,"MediaStreams":"# + tracks + tuner + "}"
            let source = try JSONDecoder().decode(PlaybackInformation.Source.self, from: Data(body.utf8))
            let information = PlaybackInformation(method: "Transcode", streamURL: url, source: source,
                                                  sourceID: "tuner-source", playSessionID: "live-play")
            XCTAssertTrue(source.tracks.isEmpty)
            XCTAssertNil(information.video)
            XCTAssertTrue(information.audio.isEmpty)
            XCTAssertTrue(information.subtitles.isEmpty)
            XCTAssertEqual(information.sourceVideo?.codec, hasOpenedTuner ? "H.264" : nil)
            XCTAssertEqual(information.sourceVideo?.resolution, hasOpenedTuner ? "320 × 240" : nil)
            XCTAssertEqual(information.sourceAudio.compactMap(\.codec), hasOpenedTuner ? ["AAC", "Dolby Digital"] : [])
            XCTAssertEqual(information.sourceAudio.compactMap(\.channels), hasOpenedTuner ? [1, 6] : [])
            XCTAssertEqual(Set(information.sourceAudio.map(\.id)).count, information.sourceAudio.count)
            XCTAssertEqual(information.displayedMethod(for: .jellyfin), "Server Stream")
            XCTAssertNil(information.deliveredVideo)
            XCTAssertNil(information.deliveredAudio)
        }
    }

    func testStockJellyfinRoutesThatExplicitlyDisallowCopyShowAnEncodeRequest() throws {
        let routes = [
            ("/jellyfin/Videos/title/master.m3u8", "VideoCodec=h264,hevc&allowVideoStreamCopy=false"),
            ("/jellyfin/Videos/title/main.m3u8", "AudioCodec=aac&AllowAudioStreamCopy=FALSE"),
            ("/jellyfin/Videos/title/stream.mp4", "VideoCodec=h264&allowVideoStreamCopy=false&Static=false"),
            ("/jellyfin/Audio/title/stream.mp3", "AudioCodec=mp3&AllowAudioStreamCopy=false"),
        ]
        for (route, query) in routes {
            let information = try preparedInformation(path: route, query: query)
            XCTAssertEqual(information.displayedMethod(for: .jellyfin), "Transcoding Requested", route)
        }
    }

    func testJellyfinKeepsUncertainOrContradictoryOutputAsServerStream() throws {
        let queries = [
            "VideoCodec=h264&AllowVideoStreamCopy=true",
            "VideoCodec=h264&AllowVideoStreamCopy=false&allowvideostreamcopy=true",
            "VideoCodec=h264&videocodec=copy&AllowVideoStreamCopy=false",
            "VideoCodec=copy,h264&AllowVideoStreamCopy=false",
            "VideoCodec=&AllowVideoStreamCopy=false",
            "AudioCodec=aac&AllowVideoStreamCopy=false",
            "VideoCodec=h264&AllowVideoStreamCopy=false&Static=true",
            "VideoCodec=h264&AllowVideoStreamCopy=false&Static=false&static=true",
            "VideoCodec=h264,,hevc&AllowVideoStreamCopy=false",
            "AudioCodec=aac&AllowAudioStreamCopy=false&AudioStreamIndex=-1",
            "AudioCodec=aac&AllowAudioStreamCopy=false&AudioStreamIndex=2",
            "VideoCodec=h264&AllowVideoStreamCopy=false&VideoStreamIndex=-1",
        ]
        for query in queries {
            let information = try preparedInformation(query: query)
            XCTAssertEqual(information.displayedMethod(for: .jellyfin), "Server Stream", query)
        }
        let unknownRoute = try preparedInformation(path: "/jellyfin/relay/master.m3u8",
                                                   query: "VideoCodec=h264&AllowVideoStreamCopy=false")
        let unknownAudio = try preparedInformation(path: "/jellyfin/Audio/title/stream.mp3",
                                                   query: "VideoCodec=h264&AllowVideoStreamCopy=false")
        let noSourceTrack = try preparedInformation(query: "VideoCodec=h264&AllowVideoStreamCopy=false",
                                                     includeSource: false)
        for information in [unknownRoute, unknownAudio, noSourceTrack] {
            XCTAssertEqual(information.displayedMethod(for: .jellyfin), "Server Stream")
        }
    }

    // The server's direct-play failure reasons and offered codecs need not describe the delivered tracks.
    func testJellyfinShowsSeparateProcessingRequestsForTheSelectedTracks() throws {
        let information = try preparedInformation(query:
            "VideoCodec=copy&VideoStreamIndex=0&AudioCodec=aac&AllowAudioStreamCopy=false&AudioStreamIndex=1"
            + "&TranscodeReasons=ContainerNotSupported,VideoCodecNotSupported,AudioChannelsNotSupported"
        )
        XCTAssertEqual(information.jellyfinVideoRequest, .copy)
        XCTAssertEqual(information.jellyfinAudioRequest, .encode)
        XCTAssertNil(information.deliveredVideo)
        XCTAssertNil(information.deliveredAudio)
        XCTAssertEqual(information.displayedMethod(for: .jellyfin), "Transcoding Requested")
    }

    func testJellyfinDoesNotTreatMatchingCodecsAndReasonsAsCopyOrEncodeEvidence() throws {
        let information = try preparedInformation(query:
            "VideoCodec=hevc,h264&AllowVideoStreamCopy=true&AudioCodec=aac&TranscodeReasons=AudioChannelsNotSupported"
        )
        XCTAssertNil(information.jellyfinVideoRequest)
        XCTAssertNil(information.jellyfinAudioRequest)
        XCTAssertEqual(information.displayedMethod(for: .jellyfin), "Server Stream")
    }

    func testJellyfinIgnoresConflictingRouteFlagsAndUnmatchedStreamIndices() throws {
        let information = try preparedInformation(query:
            "VideoCodec=copy&AllowVideoStreamCopy=false&AudioCodec=aac&AllowAudioStreamCopy=false&AudioStreamIndex=0"
        )
        XCTAssertNil(information.jellyfinVideoRequest)
        XCTAssertNil(information.jellyfinAudioRequest)
        XCTAssertNil(try preparedInformation(query: "VideoCodec=copy&videoCodec=hevc").jellyfinVideoRequest)
        XCTAssertNil(try preparedInformation(query: "VideoCodec=copy&AllowVideoStreamCopy=false&allowvideostreamcopy=true").jellyfinVideoRequest)
        XCTAssertNil(try preparedInformation(method: "DirectPlay", query: "VideoCodec=copy").jellyfinVideoRequest)
        XCTAssertNil(try preparedInformation(query: "VideoCodec=copy&Params=opaque").jellyfinVideoRequest)
    }

    func testJellyfinDoesNotCompareDeliveryWithAnUnmatchedSourceOrSession() async throws {
        let local = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        for query in [
            "MediaSourceId=alternate&PlaySessionId=current",
            "MediaSourceId=selected&PlaySessionId=older",
            "MediaSourceId=selected&mediasourceid=alternate&PlaySessionId=current",
        ] {
            let basic = try preparedInformation(path: "/jellyfin/Videos/title/stream.mp4",
                                                query: query + "&VideoCodec=copy",
                                                sourceID: "selected", sessionID: "current")
            let delivered = await basic.addingAssetTracks(AVURLAsset(url: local), observesJellyfinDelivery: true)
            XCTAssertNil(delivered.jellyfinVideoRequest)
            XCTAssertNil(delivered.deliveredVideo)
            XCTAssertNil(delivered.convertedVideoSourceCodec)
            XCTAssertEqual(delivered.displayedMethod(for: .jellyfin), "Server Stream")
        }
    }

    func testJellyfinReadsDeliveredVideoIndependentlyOfTheSourceAndOfferedCodecs() async throws {
        let local = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let basic = try preparedInformation(path: "/jellyfin/Videos/title/stream.mp4", query: "VideoCodec=hevc,h264&AllowVideoStreamCopy=false")
        let delivered = await basic.addingAssetTracks(AVURLAsset(url: local), observesJellyfinDelivery: true)
        XCTAssertEqual(delivered.video?.codec, "HEVC")
        XCTAssertEqual(delivered.deliveredVideo?.codec, "H.264")
        XCTAssertEqual(delivered.deliveredVideo?.resolution, "960 × 540")
        XCTAssertEqual(delivered.convertedVideoSourceCodec, "HEVC")
        XCTAssertEqual(delivered.output?.videoCodec, "HEVC, H.264")
        XCTAssertNil(delivered.deliveredAudio)
        XCTAssertEqual(delivered.audio.first?.channels, 6)
        let hls = try preparedInformation(query: "VideoCodec=hevc,h264")
        let ambiguous = await hls.addingAssetTracks(AVURLAsset(url: local), observesJellyfinDelivery: true)
        XCTAssertNil(ambiguous.deliveredVideo)
        XCTAssertNil(ambiguous.convertedVideoSourceCodec)
    }

    func testJellyfinPresentationLeavesCaptionProfileEvidenceUnchanged() throws {
        let direct = try preparedInformation(method: "DirectPlay", query: "")
        let prepared = try preparedInformation(query: "VideoCodec=hevc")
        XCTAssertEqual(direct.displayedMethod(for: .jellyfin), "Direct Play")
        XCTAssertEqual(prepared.displayedMethod(for: .jellyfin), "Server Stream")
        XCTAssertTrue(direct.usesHDRCaptionProfile)
        XCTAssertFalse(prepared.usesHDRCaptionProfile)
        XCTAssertEqual(prepared.video?.range, "HDR10")
    }

    private func preparedInformation(method: String = "Transcode",
                                     path: String = "/jellyfin/Videos/title/master.m3u8",
                                     query: String, includeSource: Bool = true,
                                     sourceID: String? = nil, sessionID: String? = nil) throws -> PlaybackInformation {
        let url = try XCTUnwrap(URL(string: "https://jellyfin.example.invalid" + path + "?" + query))
        let metadata = #"""
        {"MediaStreams":[
            {"Type":"Video","Index":0,"Codec":"hevc","VideoRangeType":"HDR10"},
            {"Type":"Audio","Index":1,"Codec":"aac","Channels":6}
        ]}
        """#
        let source = includeSource
            ? try JSONDecoder().decode(PlaybackInformation.Source.self, from: Data(metadata.utf8)) : nil
        return PlaybackInformation(method: method, streamURL: url, source: source,
                                   sourceID: sourceID, playSessionID: sessionID)
    }

    func testResolverDescribesTheSelectedVersionAndIgnoresMalformedTrackDetails() async throws {
        let url = try XCTUnwrap(URL(string: "https://media.example.net/jellyfin"))
        let request = PlaybackRequest(title: "Movie", itemID: "film", serverURL: url, userID: "viewer",
                                      authorization: "test", accessToken: "probe-secret", usesJellyfinEDL: false,
                                      mediaSourceID: "hdr", serverKind: .jellyfin)
        let server = PlaybackServer(request: request, baseURL: url, transport: { request in
            let address = try XCTUnwrap(request.url)
            let data = Data("""
            {"MediaSources":[
              {"Id":"sdr","Container":"mp4","SupportsDirectPlay":true},
              {"Id":"HDR","Container":"mkv","SupportsDirectPlay":true,"Bitrate":68000000,
               "Size":62500000000,"Path":"/private/folder/clip.mkv","MediaStreams":[
                {"Type":"Video","Index":0,"Codec":"hevc","Profile":"Main 10","Width":3840,"Height":2160,
                 "RealFrameRate":23.976025,"VideoRange":"HDR","VideoRangeType":"HDR10"},
                {"Type":"Audio","Index":1,"Codec":"truehd","Channels":8,"Language":"eng","Title":"TrueHD Atmos 7.1"},
                {"Type":"Subtitle","Index":2,"Codec":"pgssub","Language":"ger","IsForced":true},
                {"Type":"Video","Index":"bad","Codec":false,"Width":"bad"}]}]}
            """.utf8)
            return (data, try XCTUnwrap(HTTPURLResponse(url: address, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        let stream = try await server.resolve()
        let information = try XCTUnwrap(stream.information)
        XCTAssertEqual(information.methodTitle, "Direct Play")
        XCTAssertEqual(information.container, "MKV")
        XCTAssertEqual(information.bitRate, 68_000_000)
        XCTAssertEqual(information.size, 62_500_000_000)
        XCTAssertEqual(information.video?.codec, "HEVC")
        XCTAssertEqual(information.video?.resolution, "3840 × 2160")
        XCTAssertEqual(information.video?.frameRate ?? 0, 23.976, accuracy: 0.001)
        XCTAssertEqual(information.video?.range, "HDR10")
        XCTAssertEqual(information.audio.map(\.channels), [8])
        XCTAssertEqual(information.audio.first?.title, "TrueHD Atmos 7.1")
        XCTAssertEqual(information.subtitles.map(\.isForced), [true])
        XCTAssertFalse(String(describing: information).contains("/private/folder"))
    }

    func testVerifiedJellyfinEmbeddedSeriesProbeKeepsTheSourceAndCanFallBackToTheSameServerTrack() async throws {
        let url = try XCTUnwrap(URL(string: "https://media.example.net/jellyfin"))
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "exact")
        selection.subtitles = .track(7)
        selection.prefersNativeJellyfinSeriesSubtitle = true
        let playback = PlaybackRequest(title: "Episode", itemID: "episode", serverURL: url, userID: "viewer",
                                       authorization: "test", accessToken: "token", usesJellyfinEDL: false,
                                       mediaSourceID: "exact", isEpisode: true, serverKind: .jellyfin, trackSelection: selection)
        let server = PlaybackServer(request: playback, baseURL: url, transport: { request in
            let address = try XCTUnwrap(request.url)
            let body = try XCTUnwrap(request.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(payload["UserId"] as? String, "viewer")
            XCTAssertEqual(payload["MediaSourceId"] as? String, "exact")
            if payload["EnableDirectPlay"] as? Bool == true {
                XCTAssertNil(payload["SubtitleStreamIndex"])
                XCTAssertNil(payload["AlwaysBurnInSubtitleWhenTranscoding"])
            } else {
                XCTAssertEqual(payload["SubtitleStreamIndex"] as? Int, 7)
                XCTAssertEqual(payload["AlwaysBurnInSubtitleWhenTranscoding"] as? Bool, true)
            }
            let reply = Data("""
            {"PlaySessionId":"fixture","MediaSources":[
              {"Id":"other","Container":"mp4","SupportsDirectPlay":true},
              {"Id":"exact","Container":"mp4","SupportsDirectPlay":true,
               "TranscodingUrl":"/jellyfin/Videos/episode/master.m3u8?MediaSourceId=exact&SubtitleStreamIndex=7&SubtitleMethod=Encode",
               "MediaStreams":[{"Type":"Subtitle","Index":7,"Codec":"mov_text","Language":"fra","IsExternal":false}]}
            ]}
            """.utf8)
            return (reply, try XCTUnwrap(HTTPURLResponse(url: address, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        let native = try await server.resolve(preferringNativeJellyfinSubtitle: true)
        XCTAssertEqual(native.sourceID, "exact")
        XCTAssertEqual(native.information?.methodTitle, "Direct Play")
        let negotiated = try await server.resolve()
        XCTAssertEqual(negotiated.sourceID, native.sourceID)
        XCTAssertEqual(negotiated.information?.methodTitle, "Transcoding")
    }

    func testAVAssetSuppliesLocalVideoInformationWithoutAPlaybackInfoResponse() async throws {
        let local = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let information = await PlaybackInformation(method: "DirectPlay", localURL: local)
            .addingAssetTracks(AVURLAsset(url: local))
        XCTAssertEqual(information.container, "MP4")
        XCTAssertEqual(information.video?.codec, "H.264")
        XCTAssertEqual(information.video?.resolution, "960 × 540")
        XCTAssertEqual(information.video?.frameRate, 24)
    }
}
