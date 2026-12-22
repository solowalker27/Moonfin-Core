import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class PlaybackEpisodeTrackSelectionTests: XCTestCase {
    func testLanguageAliasesAndExactTitlesMatchNewIndicesWithoutTreatingForcedAsFull() throws {
        let fullFrench = try XCTUnwrap(identity("fre", "Full French"))
        let forcedFrench = try XCTUnwrap(identity("fr-CA", "French Forced", forced: true))
        let candidates = [
            (id: 12, track: try XCTUnwrap(identity("br", "Full French"))),
            (id: 21, track: try XCTUnwrap(identity("fra", "French Forced", forced: true))),
            (id: 30, track: try XCTUnwrap(identity("fr-FR", "Commentary"))),
            (id: 32, track: try XCTUnwrap(identity("fr-FR", "  FULL FRENCH ")))
        ]
        XCTAssertEqual(fullFrench.match(in: candidates), 32)
        XCTAssertEqual(forcedFrench.match(in: candidates), 21)
        XCTAssertNil(fullFrench.match(in: [candidates[0], candidates[1]]))
        XCTAssertTrue(PlaybackEpisodeTrackIdentity.namesForcedSubtitles("French Forced"))
        XCTAssertFalse(PlaybackEpisodeTrackIdentity.namesForcedSubtitles("French Non-Forced"))
    }

    func testUniqueLanguageFallbackAndAmbiguousMatchesKeepTheNewEpisodeDefault() throws {
        let old = try XCTUnwrap(identity("jpn", "Japanese original"))
        let first = (id: 7, track: try XCTUnwrap(identity("ja-JP", "Japanese")))
        let second = (id: 8, track: try XCTUnwrap(identity("ja", "Alternate Japanese")))
        XCTAssertEqual(old.match(in: [first]), 7)
        XCTAssertNil(old.match(in: [first, second]))

        let named = try XCTUnwrap(identity("ja", "Japanese"))
        XCTAssertEqual(named.match(in: [first, second]), 7)
        XCTAssertNil(named.match(in: [first, (id: 9, track: first.track), second]))
        XCTAssertNil(identity("und", "Japanese"))
        XCTAssertNil(identity("mul", "Japanese"))
        XCTAssertNil(identity(nil, "Japanese"))
    }

    func testAutomaticAndExplicitSubtitlesOffAreDifferentIntent() {
        let automatic = PlaybackEpisodeTrackSelection()
        let off = PlaybackEpisodeTrackSelection(subtitle: .off)
        XCTAssertTrue(automatic.isEmpty)
        XCTAssertFalse(off.isEmpty)
        XCTAssertNil(automatic.subtitle)
        XCTAssertEqual(off.subtitle, .off)
    }

    func testJellyfinSeriesPrimarySubtitleRestoresTheUniqueFullMatchAndRejectsAmbiguousChoices() throws {
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: seriesSubtitleViewer(), seriesID: "exact"))
        let initial = try subtitleTracks([(5, "eng", "English", false)])
        var memory = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(memory.remember(.track(5), for: scope, in: initial))

        let moved = try subtitleTracks([(5, "eng", "English (Forced)", true), (9, "en", "English", false)])
        let restored = JellyfinSeriesPrimarySubtitleChoices(data: memory.data)
        XCTAssertEqual(restored.restored(for: scope, in: moved), .track(9))
        let ambiguous = moved + (try subtitleTracks([(19, "eng", "English", false)]))
        XCTAssertNil(restored.restored(for: scope, in: ambiguous))
        XCTAssertFalse(memory.remember(.track(19), for: scope, in: ambiguous))
        let forcedOnly = try subtitleTracks([(5, "eng", "English (Forced)", true)])
        XCTAssertNil(restored.restored(for: scope, in: forcedOnly))
    }

    func testJellyfinSeriesPrimarySubtitleOffIsAccountScopedAndAutomaticDoesNotReplaceIt() throws {
        let viewer = try seriesSubtitleViewer()
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: viewer, seriesID: "exact"))
        var memory = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(memory.remember(.off, for: scope, in: []))
        XCTAssertFalse(memory.remember(.automatic, for: scope, in: []))
        let restored = JellyfinSeriesPrimarySubtitleChoices(data: memory.data)
        XCTAssertEqual(restored.restored(for: scope, in: []), .off)
        let guest = try seriesSubtitleViewer(viewer: "other")
        let differentServer = try seriesSubtitleViewer(server: "https://other.fixture.invalid")
        for (session, series) in [(viewer, "other"), (guest, "exact"), (differentServer, "exact")] {
            let decoy = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: session, seriesID: series))
            XCTAssertNil(restored.restored(for: decoy, in: []))
        }
    }

    #if os(iOS) && targetEnvironment(simulator)
    @MainActor
    func testStockJellyfinIPhoneDeliberateSeriesAudioRendersTheRememberedExactSource() async throws {
        try await verifyStockJellyfinIPhoneSeriesAudio(usesNextUp: false)
    }

    @MainActor
    func testStockJellyfinIPhoneNextUpDecodesTheRememberedAudioAfterAnAcceptedStop() async throws {
        try await verifyStockJellyfinIPhoneSeriesAudio(usesNextUp: true)
    }

    @MainActor
    func testStockJellyfinIPhoneManualEpisodeDecodesTheDurableAudioAfterAnAcceptedStop() async throws {
        try await verifyStockJellyfinIPhoneSeriesAudio(usesNextUp: false, usesManualEpisodes: true)
    }

    @MainActor
    func testSeedJellyfinIPhoneEpisodePickerDurableAudio() throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_IPHONE_JELLYFIN_MANUAL_AUDIO_SEED_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Use the exact authenticated Jellyfin Episodes Audio fixture.")
        }
        let viewer = ServerSession(baseURL: address.appending(path: "scope"), serverName: "Jellyfin Episodes Audio",
                                   kind: .jellyfin, userID: "fixture", userName: "Viewer", token: "scope-fixture-token",
                                   deviceID: "fixture-iphone-manual-audio")
        let scope = try XCTUnwrap(JellyfinSeriesAudioChoices.Scope(session: viewer, seriesID: "gallery-first"))
        let defaults = UserDefaults.standard
        defaults.set("useThisProfile", forKey: "startupAccountBehavior")
        defaults.set(viewer.accountID, forKey: "preferredStartupAccount")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "finishedWelcome")
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(viewer)
        XCTAssertEqual(accounts.active, viewer)
        let tracks = try JSONDecoder().decode(PlaybackInformation.MediaStreams.self, from: Data("""
        [{"Type":"Audio","Index":2,"Language":"jpn","Title":"Japanese","Codec":"aac"}]
        """.utf8)).tracks
        let japanese = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: "Japanese"))
        var memory = JellyfinSeriesAudioChoices(data: Data())
        XCTAssertTrue(memory.remember(japanese, for: scope, in: tracks))
        defaults.set(memory.data, forKey: JellyfinSeriesAudioChoices.storageKey)
    }

    @MainActor
    private func verifyStockJellyfinIPhoneSeriesAudio(usesNextUp: Bool, usesManualEpisodes: Bool = false) async throws {
        struct Episode: Decodable {
            let id: String
            let source: String
            let audioIndex: Int
        }
        struct Series: Decodable {
            let series: String
            let first: Episode
            let second: Episode
        }
        struct Fixture: Decodable {
            let url: URL
            let user: String
            let password: String
            let control: URL
            let key: String
            let primarySeries: Series
        }
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_IPHONE_STOCK_SERIES_AUDIO_FIXTURE"] else {
            throw XCTSkip("Use the authorized stock Jellyfin two-episode iPhone audio fixture.")
        }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(input.utf8))
        XCTAssertEqual(fixture.url.host, "127.0.0.1")
        let exact = fixture.primarySeries
        XCTAssertNotEqual(exact.first.audioIndex, exact.second.audioIndex)
        let viewer = try await MediaServer.signIn(baseURL: fixture.url, kind: .jellyfin, username: fixture.user,
                                                  password: fixture.password, deviceID: "fixture-iphone-series-audio-meter")
        let server = MediaServer(session: viewer)
        let scope = try XCTUnwrap(JellyfinSeriesAudioChoices.Scope(session: viewer, seriesID: exact.series))
        func request(for episode: Episode) async throws -> PlaybackRequest {
            let item = try await server.item(episode.id)
            return PlaybackRequest(title: item.name, itemID: item.id, serverURL: viewer.baseURL, userID: viewer.userID,
                                   authorization: viewer.authorization, accessToken: viewer.token, usesJellyfinEDL: true,
                                   mediaSourceID: episode.source, runtimeTicks: item.runtimeTicks, isEpisode: true,
                                   deviceID: viewer.deviceID, serverKind: viewer.kind, accountID: viewer.accountID,
                                   episodeContext: PlaybackEpisodeContext(item: item))
        }
        func selectedLanguage(in item: AVPlayerItem) async throws -> String? {
            let loaded = try await item.asset.loadMediaSelectionGroup(for: .audible)
            let group = try XCTUnwrap(loaded)
            let tag = item.currentMediaSelection.selectedMediaOption(in: group)?.extendedLanguageTag
            return PlaybackEpisodeTrackIdentity(language: tag, title: nil)?.language
        }

        let first = try await request(for: exact.first)
        var following = try await request(for: exact.second)
        let current = NativePlayerSession(request: first, observesNextUp: usesNextUp)
        defer { current.stop() }
        await current.start()
        current.player.pause()
        XCTAssertEqual(current.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(current.remoteSubtitleTarget?.sourceID, exact.first.source)
        XCTAssertEqual(current.navigationPosition, 6, accuracy: 1)
        let item = try XCTUnwrap(current.player.currentItem)
        let initialLanguage = try await selectedLanguage(in: item)
        XCTAssertEqual(initialLanguage, "en")
        let initialFrequency = try await NativeEpisodeAudioMeter().decodeSelectedPart(of: item, language: "en", time: 6)
        XCTAssertEqual(initialFrequency, 440, accuracy: 35)
        let deadline = ContinuousClock.now + .seconds(5)
        while current.audioTracks.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(75))
        }
        let japanese = try XCTUnwrap(current.audioTracks.first { $0.episodeIdentity?.language == "ja" })
        let saved: JellyfinSeriesAudioChoices
        var manualFrequency: Double?
        if usesManualEpisodes {
            var memory = JellyfinSeriesAudioChoices(data: Data())
            let identity = try XCTUnwrap(japanese.episodeIdentity)
            let provider = try XCTUnwrap(current.playbackInformation?.audio)
            XCTAssertTrue(memory.remember(identity, for: scope, in: provider))
            saved = memory
            XCTAssertNil(current.episodeTrackSelection.audio)
        } else {
            XCTAssertNil(current.updatedSeriesAudio(for: japanese.id, viewer: viewer, data: Data()))
            current.selectAudioTrack(japanese.id)
            let changedLanguage = try await selectedLanguage(in: item)
            XCTAssertEqual(changedLanguage, "ja")
            let unrelated = try seriesSubtitleViewer(viewer: "other")
            XCTAssertNil(current.updatedSeriesAudio(for: japanese.id, viewer: unrelated, data: Data()))
            let data = try XCTUnwrap(current.updatedSeriesAudio(for: japanese.id, viewer: viewer, data: Data()))
            XCTAssertNil(current.updatedSeriesAudio(for: japanese.id, viewer: viewer, data: data))
            let frequency = try await NativeEpisodeAudioMeter().decodeSelectedPart(of: item, language: "ja", time: 6)
            XCTAssertEqual(frequency, 880, accuracy: 35)
            manualFrequency = frequency
            saved = JellyfinSeriesAudioChoices(data: data)
        }
        if usesNextUp || usesManualEpisodes {
            if usesManualEpisodes {
                guard case .ordinary(let currentTracks) = await current.stopForEpisodeSwitch(requiring: .confirmedJellyfin) else {
                    return XCTFail("Stock Jellyfin must accept the precise old manual episode Stop.")
                }
                XCTAssertNil(currentTracks.audio)
            } else {
                let duration = Double(try XCTUnwrap(first.runtimeTicks)) / 10_000_000
                await current.seekFromNavigation(to: duration, reportsActivity: false)
                let finished = try XCTUnwrap(current.finishedReport)
                let accepted = await finished.stop.value
                XCTAssertTrue(accepted)
            }
            following.mediaSourceID = nil
            let unrelatedViewer = try seriesSubtitleViewer(viewer: "unrelated")
            XCTAssertNil(saved.episodeStartup(from: first, to: following, viewer: unrelatedViewer))
            XCTAssertNil(JellyfinSeriesAudioChoices(data: Data()).episodeStartup(from: first, to: following, viewer: viewer))
            let unrelatedEpisode = try JSONDecoder().decode(MediaItem.self, from: Data("""
            {"Id":"different-episode","Name":"Another episode","Type":"Episode","SeriesId":"different-series"}
            """.utf8))
            var unrelated = following
            unrelated.episodeContext = PlaybackEpisodeContext(item: unrelatedEpisode)
            XCTAssertNil(saved.episodeStartup(from: first, to: unrelated, viewer: viewer))
            following.jellyfinSeriesAudioStartup = try XCTUnwrap(saved.episodeStartup(from: first, to: following, viewer: viewer))
        } else {
            await current.stopAndWaitForReporting()
            following.jellyfinSeriesAudioStartup = try XCTUnwrap(saved.startup(for: scope, itemID: exact.second.id,
                                                                              sourceID: exact.second.source))
        }
        let successor = NativePlayerSession(request: following)
        defer { successor.stop() }
        await successor.start()
        successor.player.pause()
        XCTAssertEqual(successor.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(successor.remoteSubtitleTarget?.sourceID, exact.second.source)
        XCTAssertEqual(successor.navigationPosition, 9, accuracy: 1)
        let providerAudio = try XCTUnwrap(successor.playbackInformation?.audio)
        XCTAssertEqual(saved.restored(for: scope, in: providerAudio), exact.second.audioIndex)
        let reused = try XCTUnwrap(providerAudio.first { $0.id == exact.first.audioIndex })
        XCTAssertEqual(PlaybackEpisodeTrackIdentity(language: reused.language, title: nil)?.language, "en")
        XCTAssertTrue(providerAudio.contains { PlaybackEpisodeTrackIdentity(language: $0.language, title: nil)?.language == "de" })
        if usesNextUp || usesManualEpisodes {
            let stream = PlaybackServer.Stream(url: viewer.baseURL, sourceID: exact.second.source,
                                               sessionID: nil, liveStreamID: nil, runtime: nil, method: "DirectPlay",
                                               information: successor.playbackInformation)
            let startup = try XCTUnwrap(following.jellyfinSeriesAudioStartup)
            XCTAssertEqual(startup.resolve(for: following, in: stream)?.language, "ja")
            var incoming = following
            var explicit = PlaybackTrackSelection()
            explicit.changeSource(to: exact.second.source)
            explicit.audioIndex = try XCTUnwrap(providerAudio.first { $0.id == exact.first.audioIndex }).id
            incoming.trackSelection = explicit
            XCTAssertNil(startup.resolve(for: incoming, in: stream))
        }
        let restoredItem = try XCTUnwrap(successor.player.currentItem)
        let restoredLanguage = try await selectedLanguage(in: restoredItem)
        XCTAssertEqual(restoredLanguage, "ja")
        let restoredFrequency = try await NativeEpisodeAudioMeter().decodeSelectedPart(of: restoredItem, language: "ja", time: 9)
        XCTAssertEqual(restoredFrequency, 880, accuracy: 35)
        if (usesNextUp || usesManualEpisodes), #available(iOS 27, *) {
            let live = NativeEpisodeAudioMeter()
            try await live.observe(restoredItem, language: "ja")
            successor.player.play()
            let limit = ContinuousClock.now + .seconds(5)
            while live.frequency == 0, ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(150))
            }
            XCTAssertEqual(live.frequency, 880, accuracy: 65)
            print("Stock iPhone \(usesManualEpisodes ? "Episodes" : "Next Up") live PCM: \(live.frequency) Hz on the authorized nine-second Direct Play source.")
        }
        await successor.stopAndWaitForReporting()

        let stale = try XCTUnwrap(saved.startup(for: scope, itemID: exact.second.id, sourceID: exact.first.source))
        following.jellyfinSeriesAudioStartup = stale
        let sameEpisode = NativePlayerSession(request: following)
        defer { sameEpisode.stop() }
        await sameEpisode.start()
        sameEpisode.player.pause()
        XCTAssertEqual(sameEpisode.remoteSubtitleTarget?.sourceID, exact.second.source)
        let unchangedItem = try XCTUnwrap(sameEpisode.player.currentItem)
        let unchangedLanguage = try await selectedLanguage(in: unchangedItem)
        XCTAssertEqual(unchangedLanguage, "en")
        await sameEpisode.stopAndWaitForReporting()
        if usesManualEpisodes {
            struct Receipt: Decodable { let preferencesUnchanged: Bool }
            XCTAssertEqual(fixture.control.host(), "127.0.0.1")
            var request = URLRequest(url: fixture.control.appending(path: "fixture/phone-series-state"))
            request.setValue(fixture.key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertTrue(try JSONDecoder().decode(Receipt.self, from: data).preferencesUnchanged)
        }
        if let manualFrequency { print("Stock iPhone decoded deliberate Japanese at \(manualFrequency) Hz.") }
        print("Stock iPhone decoded default English at \(initialFrequency) Hz and restored Japanese at \(restoredFrequency) Hz on the exact source clocks.")
    }

    @MainActor
    func testSeedJellyfinIPhoneEpisodePickerDurableSubtitle() throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_IPHONE_JELLYFIN_EPISODE_PICKER_SAVED_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run the disposable authenticated Jellyfin Episodes fixture.")
        }
        let server = ServerSession(baseURL: address.appending(path: "scope"), serverName: "Jellyfin Episodes captions",
                                   kind: .jellyfin, userID: "fixture", userName: "Viewer", token: "scope-fixture-token",
                                   deviceID: "fixture-iphone-episodes")
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: server, seriesID: "gallery-first"))
        let defaults = UserDefaults.standard
        defaults.set("useThisProfile", forKey: "startupAccountBehavior")
        defaults.set(server.accountID, forKey: "preferredStartupAccount")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "finishedWelcome")
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(server)
        XCTAssertEqual(accounts.active, server)
        let tracks = try subtitleTracks([(71, "fra", "French Dialogue", false)])
        var choices = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(choices.remember(.track(71), for: scope, in: tracks))
        defaults.set(choices.data, forKey: JellyfinSeriesPrimarySubtitleChoices.storageKey)
    }

    @MainActor
    func testStockJellyfinIPhoneNextUpRetainsTheExactCurrentCaptionBeforeTheSavedChoice() async throws {
        try await verifyStockJellyfinIPhoneEpisodeSubtitle(usesEpisodePicker: false)
    }

    @MainActor
    func testStockJellyfinIPhoneManualEpisodeRetainsTheExactCurrentCaptionBeforeTheSavedChoice() async throws {
        try await verifyStockJellyfinIPhoneEpisodeSubtitle(usesEpisodePicker: true)
    }

    @MainActor
    private func verifyStockJellyfinIPhoneEpisodeSubtitle(usesEpisodePicker: Bool) async throws {
        struct Episode: Decodable {
            let id: String
            let source: String
            let fullIndex: Int
        }
        struct Series: Decodable {
            let series: String
            let first: Episode
            let second: Episode
        }
        struct Fixture: Decodable {
            let url: URL
            let user: String
            let password: String
            let primarySeries: Series
        }
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_IPHONE_STOCK_NEXT_UP_CAPTION_FIXTURE"],
              let data = input.data(using: .utf8) else { throw XCTSkip("Use the disposable exact stock Jellyfin episode fixture.") }
        let fixture = try JSONDecoder().decode(Fixture.self, from: data)
        XCTAssertEqual(fixture.url.host, "127.0.0.1")
        let viewer = try await MediaServer.signIn(baseURL: fixture.url, kind: .jellyfin, username: fixture.user,
                                                   password: fixture.password, deviceID: "fixture-iphone-next-up-stock")
        let server = MediaServer(session: viewer)
        let exact = fixture.primarySeries
        func request(for episode: Episode) async throws -> PlaybackRequest {
            let item = try await server.item(episode.id)
            return PlaybackRequest(title: item.name, itemID: item.id, serverURL: viewer.baseURL, userID: viewer.userID,
                                   authorization: viewer.authorization, accessToken: viewer.token, usesJellyfinEDL: true,
                                   mediaSourceID: episode.source, runtimeTicks: item.runtimeTicks, isEpisode: true,
                                   deviceID: viewer.deviceID, serverKind: viewer.kind, accountID: viewer.accountID,
                                   episodeContext: PlaybackEpisodeContext(item: item))
        }

        let old = try await request(for: exact.first)
        var next = try await request(for: exact.second)
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: viewer, seriesID: exact.series))
        let current = NativePlayerSession(request: old, observesNextUp: true)
        defer { current.stop() }
        await current.start()
        current.player.pause()
        XCTAssertEqual(current.navigationPosition, 6, accuracy: 1)

        let providerTracks = try XCTUnwrap(current.playbackInformation?.subtitles)
        let forced = try XCTUnwrap(providerTracks.first { $0.isForced })
        var memory = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(memory.remember(.track(forced.id), for: scope, in: providerTracks))
        func awaitCue(_ expected: String, from player: NativePlayerSession) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while player.subtitleText != expected, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertEqual(player.subtitleText, expected)
        }

        current.selectExternalSubtitle(exact.first.fullIndex, explicitly: true)
        try await awaitCue("Series full caption 1", from: current)
        let explicit = try XCTUnwrap(current.episodeTrackSelection.subtitle)
        try await Task.sleep(for: .milliseconds(150))
        let carrying: PlaybackEpisodeTrackSelection.Subtitle?
        if usesEpisodePicker {
            switch await current.stopForEpisodeSwitch(requiring: .confirmedJellyfin) {
            case .ordinary(let selected): carrying = selected.subtitle
            default:
                return XCTFail("Stock Jellyfin must accept stopping the exact manually selected playing source.")
            }
        } else {
            let duration = Double(try XCTUnwrap(old.runtimeTicks)) / 10_000_000
            await current.seekFromNavigation(to: duration, reportsActivity: false)
            let finished = try XCTUnwrap(current.finishedReport)
            let accepted = await finished.stop.value
            XCTAssertTrue(accepted)
            carrying = finished.jellyfinPrimarySubtitle
        }
        XCTAssertEqual(carrying, explicit)
        next.jellyfinSeriesPrimarySubtitleStartup = try XCTUnwrap(
            memory.episodeStartup(from: old, to: next, viewer: viewer, carrying: carrying)
        )

        let successor = NativePlayerSession(request: next, observesNextUp: true)
        defer { successor.stop() }
        await successor.start()
        successor.player.pause()
        try await awaitCue("Series full caption 2", from: successor)
        XCTAssertEqual(successor.remoteSubtitleTarget?.sourceID, exact.second.source)
        XCTAssertEqual(successor.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(successor.navigationPosition, 9, accuracy: 1)
        XCTAssertNotEqual(exact.first.fullIndex, exact.second.fullIndex)
        XCTAssertEqual(successor.selectedExternalSubtitle, exact.second.fullIndex)
        XCTAssertEqual(successor.episodeTrackSelection.subtitle, explicit)

        var requestedOff = next
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: exact.second.source)
        selection.subtitles = .off
        requestedOff.trackSelection = selection
        let overridden = NativePlayerSession(request: requestedOff, observesNextUp: true)
        defer { overridden.stop() }
        await overridden.start()
        overridden.player.pause()
        let asset = try XCTUnwrap(overridden.player.currentItem?.asset as? AVURLAsset)
        let source = URLComponents(url: asset.url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name.caseInsensitiveCompare("MediaSourceId") == .orderedSame }?.value
        XCTAssertEqual(source, exact.second.source)
        XCTAssertEqual(overridden.navigationPosition, 9, accuracy: 1)
        XCTAssertNil(overridden.selectedExternalSubtitle)
        XCTAssertNil(overridden.subtitleText)
    }
    #endif

    private func seriesSubtitleViewer(viewer: String = "viewer", server: String = "https://fixture.invalid") throws -> ServerSession {
        .init(baseURL: try XCTUnwrap(URL(string: server)), serverName: "Fixture", kind: .jellyfin, userID: viewer,
              userName: viewer, token: "fixture-token", deviceID: "fixture-device")
    }

    private func subtitleTracks(_ entries: [(Int, String, String, Bool)]) throws -> [PlaybackInformation.Track] {
        let streams: [[String: Any]] = entries.map { index, language, title, forced in
            ["Type": "Subtitle", "Codec": "srt", "Index": index, "Language": language, "Title": title, "IsForced": forced]
        }
        return try JSONDecoder().decode(PlaybackInformation.MediaStreams.self, from: JSONSerialization.data(withJSONObject: streams)).tracks
    }

    private func identity(_ language: String?, _ title: String, forced: Bool = false) -> PlaybackEpisodeTrackIdentity? {
        PlaybackEpisodeTrackIdentity(language: language, title: title, isForced: forced)
    }
}
