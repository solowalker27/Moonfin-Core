#if os(tvOS) && targetEnvironment(simulator)
import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class JellyfinTVNextUpFixtureTests: XCTestCase {
    // packages/playback_core/lib/src/queue_service.dart:160–189.
    func testAlbumShufflePreservesOccurrencesAndRestoresOriginalOrderWithAppendedTracks() throws {
        func request(_ id: String) -> PlaybackRequest {
            PlaybackRequest(title: id, itemID: id, serverURL: URL(string: "https://example.test"),
                            userID: "viewer", authorization: "fixture", accessToken: "fixture", usesJellyfinEDL: false,
                            isAudio: true, serverKind: .jellyfin, accountID: "viewer")
        }

        let repeated = request("same-song")
        let third = request("third")
        let radio = request("authorized-radio")
        let nextRadio = request("another-radio")
        var queue = PlaybackQueue(request: repeated)
        queue.append([repeated, third], allowRepeats: true)

        let secondID = try XCTUnwrap(queue.adjacentOccurrence(.next)?.id)
        XCTAssertTrue(queue.playAdjacentOccurrence(.next, matching: secondID))
        let firstID = try XCTUnwrap(queue.adjacentOccurrence(.previous)?.id)
        let thirdID = try XCTUnwrap(queue.adjacentOccurrence(.next)?.id)
        XCTAssertNotEqual(secondID, firstID)
        let secondPlayback = queue.playbackID

        queue.setAlbumShuffle(true)
        XCTAssertTrue(queue.isAlbumShuffled)
        XCTAssertEqual(queue.playbackID, secondPlayback)
        XCTAssertEqual(queue.current.itemID, repeated.itemID)
        XCTAssertNil(queue.adjacentOccurrence(.previous))
        queue.append([radio, nextRadio])

        var traversal = queue
        var futureIDs: [UUID] = []
        var futureItems: [String] = []
        while let next = traversal.adjacentOccurrence(.next) {
            futureIDs.append(next.id)
            futureItems.append(next.request.itemID)
            XCTAssertTrue(traversal.playAdjacentOccurrence(.next, matching: next.id))
        }
        XCTAssertTrue(futureIDs.contains(firstID))
        XCTAssertTrue(futureIDs.contains(thirdID))
        XCTAssertFalse(futureIDs.contains(secondID))
        XCTAssertEqual(futureItems.sorted(), [repeated.itemID, third.itemID, radio.itemID, nextRadio.itemID].sorted())

        queue.setAlbumShuffle(false)
        XCTAssertFalse(queue.isAlbumShuffled)
        XCTAssertEqual(queue.playbackID, secondPlayback)
        XCTAssertEqual(queue.adjacentOccurrence(.previous)?.id, firstID)
        XCTAssertEqual(queue.adjacentOccurrence(.next)?.id, thirdID)
        XCTAssertEqual(queue.upcoming.map(\.itemID), [third.itemID, radio.itemID, nextRadio.itemID])

        queue.setAlbumShuffle(true)
        while let next = queue.adjacentOccurrence(.next), queue.current.itemID != third.itemID {
            XCTAssertTrue(queue.playAdjacentOccurrence(.next, matching: next.id))
        }
        XCTAssertEqual(queue.current.itemID, third.itemID)
        let thirdPlayback = queue.playbackID
        queue.setAlbumShuffle(false)
        XCTAssertEqual(queue.current.itemID, third.itemID)
        XCTAssertEqual(queue.playbackID, thirdPlayback)
        XCTAssertEqual(queue.adjacentOccurrence(.previous)?.id, secondID)
        XCTAssertEqual(queue.upcoming.map(\.itemID), [radio.itemID, nextRadio.itemID])

        var one = PlaybackQueue(request: repeated)
        one.setAlbumShuffle(true)
        XCTAssertFalse(one.isAlbumShuffled)
    }

    func testMarkerCountdownUsesSourceBoundsAndThePinnedRingLayouts() throws {
        XCTAssertEqual(PlaybackMarkerCountdownStyle.defaultValue, .both)
        let short = try XCTUnwrap(PlaybackMarkerCountdown(style: .both, range: 4..<36, position: 6.5))
        XCTAssertEqual(short.remainingSeconds, 29)
        XCTAssertEqual(short.remainingFraction, 29.5 / 32, accuracy: 0.0001)
        XCTAssertTrue(short.showsProgress)
        XCTAssertTrue(short.showsRingNumber)
        XCTAssertFalse(short.showsInlineTimer)

        let long = try XCTUnwrap(PlaybackMarkerCountdown(style: .both, range: 4..<130, position: 70))
        XCTAssertEqual(long.remainingSeconds, 60)
        XCTAssertTrue(long.showsProgress)
        XCTAssertFalse(long.showsRingNumber)
        XCTAssertTrue(long.showsInlineTimer)

        let timer = try XCTUnwrap(PlaybackMarkerCountdown(style: .timer, range: 4..<36, position: 6.5))
        XCTAssertFalse(timer.showsProgress)
        XCTAssertFalse(timer.showsRingNumber)
        XCTAssertTrue(timer.showsInlineTimer)

        let progress = try XCTUnwrap(PlaybackMarkerCountdown(style: .progressBar, range: 4..<36, position: 3))
        XCTAssertEqual(progress.remainingFraction, 1)
        XCTAssertTrue(progress.showsProgress)
        XCTAssertFalse(progress.showsInlineTimer)
        XCTAssertFalse(progress.showsRingNumber)
        XCTAssertEqual(PlaybackMarkerCountdown(style: .progressBar, range: 4..<36, position: 37)?.remainingFraction, 0)
        XCTAssertNil(PlaybackMarkerCountdown(style: .none, range: 4..<36, position: 6))
        XCTAssertNil(PlaybackMarkerCountdown(style: .both, range: 4..<4, position: 4))
        XCTAssertNil(PlaybackMarkerCountdown(style: .both, range: 4..<36, position: .nan))
    }

    func testCreditsNextUpSearchRequiresAppleTVJellyfinAndBothPlaybackSettings() {
        let revision = UUID()
        let verified: Set<SettingsSearchIndex.Scope.Feature> = [.nextUp, .replaceCreditsWithNextUp]
        func offers(_ scope: SettingsSearchIndex.Scope) -> Bool {
            SettingsSearchIndex.results(matching: "Replace Skip Credits", scope: scope, locale: Locale(identifier: "en_US"))
                .contains { $0.route == .replaceCreditsWithNextUp }
        }
        let television = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .tv, verified: verified)
        XCTAssertTrue(offers(television))
        for feature in verified {
            var scope = television
            scope.verified.remove(feature)
            XCTAssertFalse(offers(scope))
        }
        let unavailableProviders: [ServerKind?] = [.plex, .emby, nil]
        for kind in unavailableProviders {
            var scope = television
            scope.kind = kind
            XCTAssertFalse(offers(scope))
        }
        let mobile = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .mobile, verified: verified)
        XCTAssertFalse(offers(mobile))
    }

    private func primarySeriesTestSession(user: String = "viewer", host: String = "first.fixture.invalid") throws -> ServerSession {
        let address = try XCTUnwrap(URL(string: "https://\(host)"))
        return .init(baseURL: address, serverName: "Fixture", kind: .jellyfin, userID: user,
                     userName: "Viewer", token: "fixture-token", deviceID: "fixture-device")
    }

    private func primarySeriesTestTracks(_ entries: [(Int, String?, String, Bool)]) throws -> [PlaybackInformation.Track] {
        let streams = entries.map { index, language, title, forced in
            var track: [String: Any] = ["Type": "Subtitle", "Index": index, "Codec": "srt", "Title": title, "IsForced": forced]
            track["Language"] = language
            return track
        }
        let data = try JSONSerialization.data(withJSONObject: streams)
        return try JSONDecoder().decode(PlaybackInformation.MediaStreams.self, from: data).tracks
    }

    func testJellyfinSeriesAudioRejectsAmbiguousReusedOrdinalsAndOtherViewerScopes() throws {
        let viewer = try primarySeriesTestSession()
        let scope = try XCTUnwrap(JellyfinSeriesAudioChoices.Scope(session: viewer, seriesID: "series"))
        func audio(_ entries: [(Int, String, String)]) throws -> [PlaybackInformation.Track] {
            let data = try JSONSerialization.data(withJSONObject: entries.map { index, language, title in
                ["Type": "Audio", "Codec": "aac", "Index": index, "Language": language, "Title": title] as [String: Any]
            })
            return try JSONDecoder().decode(PlaybackInformation.MediaStreams.self, from: data).tracks
        }
        let first = try audio([(4, "jpn", "Japanese Original")])
        let choice = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: "Japanese Original"))
        var saved = JellyfinSeriesAudioChoices(data: Data())
        XCTAssertTrue(saved.remember(choice, for: scope, in: first))
        XCTAssertFalse(saved.remember(choice, for: scope, in: first))
        let restored = JellyfinSeriesAudioChoices(data: saved.data)
        let following = try audio([(4, "deu", "German"), (12, "jpn", "Japanese Original"), (32, "ja", "Commentary")])
        XCTAssertEqual(restored.restored(for: scope, in: following), 12)
        let duplicates = try audio([(4, "deu", "German"), (12, "jpn", "Japanese Original"), (32, "ja", "Japanese Original")])
        XCTAssertNil(restored.restored(for: scope, in: duplicates))
        XCTAssertFalse(saved.remember(choice, for: scope, in: duplicates))
        XCTAssertNil(restored.restored(for: scope, in: try audio([(4, "deu", "German")])))
        XCTAssertNil(restored.restored(for: scope, in: try audio([(12, "jpn", "Japanese Original"), (12, "deu", "German")])))
        let otherViewer = try primarySeriesTestSession(user: "guest")
        let otherServer = try primarySeriesTestSession(host: "other.fixture.invalid")
        for (account, series) in [(viewer, "another-series"), (otherViewer, "series"), (otherServer, "series")] {
            let unrelated = try XCTUnwrap(JellyfinSeriesAudioChoices.Scope(session: account, seriesID: series))
            XCTAssertNil(restored.restored(for: unrelated, in: following))
        }
    }

    func testJellyfinNextUpAudioRequiresSameViewerSeriesAndExactNegotiatedSource() throws {
        let viewer = try primarySeriesTestSession()
        let scope = try XCTUnwrap(JellyfinSeriesAudioChoices.Scope(session: viewer, seriesID: "series"))
        func stream(id: String?, method: String = "DirectPlay", ambiguous: Bool = false) throws -> PlaybackServer.Stream {
            var tracks: [[String: Any]] = [
                ["Type": "Audio", "Index": 2, "Language": "eng", "Title": "English", "Codec": "aac"],
                ["Type": "Audio", "Index": 5, "Language": "jpn", "Title": "Japanese", "Codec": "aac"],
            ]
            if ambiguous { tracks.append(["Type": "Audio", "Index": 6, "Language": "ja", "Title": "Japanese", "Codec": "aac"]) }
            let data = try JSONSerialization.data(withJSONObject: ["Container": "mp4", "MediaStreams": tracks])
            let source = try JSONDecoder().decode(PlaybackInformation.Source.self, from: data)
            return .init(url: viewer.baseURL.appending(path: "file.mp4"), sourceID: id, sessionID: "fixture-session",
                         liveStreamID: nil, runtime: 120, method: method,
                         information: .init(method: method, source: source))
        }
        func episode(_ itemID: String, viewer: ServerSession, series: String = "series", source: String? = nil) throws -> PlaybackRequest {
            let item = try JSONDecoder().decode(MediaItem.self, from: Data("""
            {"Id":"\(itemID)","Name":"Episode","Type":"Episode","SeriesId":"\(series)"}
            """.utf8))
            return .init(title: item.name, itemID: item.id, serverURL: viewer.baseURL, userID: viewer.userID,
                         authorization: viewer.authorization, accessToken: viewer.token, usesJellyfinEDL: true,
                         mediaSourceID: source, isEpisode: true, deviceID: viewer.deviceID, serverKind: .jellyfin,
                         accountID: viewer.accountID, episodeContext: PlaybackEpisodeContext(item: item))
        }
        let negotiated = try stream(id: "edition")
        let identity = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: "Japanese"))
        var choices = JellyfinSeriesAudioChoices(data: Data())
        XCTAssertTrue(choices.remember(identity, for: scope, in: negotiated.information?.audio ?? []))
        let original = try episode("one", viewer: viewer)
        let following = try episode("two", viewer: viewer)
        let queued = try XCTUnwrap(choices.episodeStartup(from: original, to: following, viewer: viewer))
        XCTAssertEqual(queued.resolve(for: following, in: negotiated), identity)
        XCTAssertNil(queued.resolve(for: following, in: try stream(id: nil)))
        XCTAssertNil(queued.resolve(for: following, in: try stream(id: "edition", method: "DirectStream")))
        XCTAssertNil(queued.resolve(for: following, in: try stream(id: "edition", ambiguous: true)))
        let pinned = try episode("two", viewer: viewer, source: "edition")
        let pinnedStartup = try XCTUnwrap(choices.episodeStartup(from: original, to: pinned, viewer: viewer))
        XCTAssertEqual(pinnedStartup.resolve(for: pinned, in: negotiated), identity)
        XCTAssertNil(pinnedStartup.resolve(for: pinned, in: try stream(id: "different-edition")))
        XCTAssertNil(pinnedStartup.resolve(for: following, in: negotiated))
        var incomingChoice = following
        var explicit = PlaybackTrackSelection()
        explicit.audioIndex = 2
        incomingChoice.trackSelection = explicit
        XCTAssertNil(queued.resolve(for: incomingChoice, in: negotiated))
        XCTAssertNil(choices.episodeStartup(from: original, to: try episode("two", viewer: viewer, series: "other"), viewer: viewer))
        let otherViewer = try primarySeriesTestSession(user: "guest")
        XCTAssertNil(choices.episodeStartup(from: original, to: try episode("two", viewer: otherViewer), viewer: viewer))
        XCTAssertNil(queued.resolve(for: try episode("different-item", viewer: viewer), in: negotiated))
    }

    @MainActor
    func testAppleTVStockJellyfinSeriesAudioRendersTheRememberedSourceTrack() async throws {
        try await verifyStockSeriesAudio(route: .details)
    }

    @MainActor
    func testAppleTVStockJellyfinNextUpUsesTheRememberedAudioOnTheNegotiatedSource() async throws {
        try await verifyStockSeriesAudio(route: .nextUp)
    }

    @MainActor
    func testAppleTVStockJellyfinManualEpisodesUsesTheRememberedAudioAfterStop() async throws {
        try await verifyStockSeriesAudio(route: .manualEpisodes)
    }

    private enum StockSeriesAudioRoute {
        case details, nextUp, manualEpisodes
    }

    @MainActor
    private func verifyStockSeriesAudio(route: StockSeriesAudioRoute) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let rawAddress = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_URL"], let address = URL(string: rawAddress),
              address.host == "127.0.0.1", let user = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_USER"],
              let password = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_PASSWORD"],
              let firstID = env["MOONFIN_TV_PRIMARY_SERIES_FIRST_ID"], let firstSource = env["MOONFIN_TV_PRIMARY_SERIES_FIRST_SOURCE"],
              let secondID = env["MOONFIN_TV_PRIMARY_SERIES_SECOND_ID"], let secondSource = env["MOONFIN_TV_PRIMARY_SERIES_SECOND_SOURCE"],
              let series = env["MOONFIN_TV_PRIMARY_SERIES_SERIES"],
              let firstIndex = env["MOONFIN_TV_PRIMARY_SERIES_FIRST_AUDIO_INDEX"].flatMap(Int.init),
              let secondIndex = env["MOONFIN_TV_PRIMARY_SERIES_SECOND_AUDIO_INDEX"].flatMap(Int.init)
        else { throw XCTSkip("Run with the authorized stock Jellyfin two-episode audio fixture.") }
        XCTAssertNotEqual(firstIndex, secondIndex)
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: "fixture-tv-series-native-audio")
        let server = MediaServer(session: viewer)
        func request(_ itemID: String, sourceID: String) async throws -> PlaybackRequest {
            let episode = try await server.item(itemID)
            return .init(title: episode.name, itemID: itemID, serverURL: address, userID: viewer.userID,
                         authorization: viewer.authorization, accessToken: viewer.token, usesJellyfinEDL: true,
                         mediaSourceID: sourceID, runtimeTicks: episode.runtimeTicks, isEpisode: true, deviceID: viewer.deviceID,
                         serverKind: .jellyfin, accountID: viewer.accountID, episodeContext: PlaybackEpisodeContext(item: episode))
        }
        func audioGroup(in item: AVPlayerItem) async throws -> AVMediaSelectionGroup {
            let group = try await item.asset.loadMediaSelectionGroup(for: .audible)
            return try XCTUnwrap(group)
        }
        func language(_ option: AVMediaSelectionOption?) -> String? {
            PlaybackEpisodeTrackIdentity(language: option?.extendedLanguageTag, title: nil)?.language
        }

        let first = try await request(firstID, sourceID: firstSource)
        var following = try await request(secondID, sourceID: secondSource)
        let current = NativePlayerSession(request: first)
        defer { current.stop() }
        await current.start()
        current.player.pause()
        XCTAssertEqual(current.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(current.navigationPosition, 6, accuracy: 1)
        let item = try XCTUnwrap(current.player.currentItem)
        let group = try await audioGroup(in: item)
        XCTAssertEqual(language(item.currentMediaSelection.selectedMediaOption(in: group)), "en")
        let initialFrequency = try await NativeEpisodeAudioMeter().decodeSelectedPart(of: item, language: "en", time: 6)
        XCTAssertEqual(initialFrequency, 440, accuracy: 35)
        let japanese = try XCTUnwrap(group.options.first { language($0) == "ja" })
        item.select(japanese, in: group)
        let loaded = ContinuousClock.now + .seconds(5)
        while current.audioTracks.isEmpty, ContinuousClock.now < loaded { try await Task.sleep(for: .milliseconds(75)) }
        let data = try XCTUnwrap(current.updatedSeriesAudio(for: japanese, in: group, viewer: viewer, data: Data()))
        XCTAssertNil(current.updatedSeriesAudio(for: japanese, in: group, viewer: viewer, data: data))
        let currentFrequency = try await NativeEpisodeAudioMeter().decodeSelectedPart(of: item, language: "ja", time: 6)
        XCTAssertEqual(currentFrequency, 880, accuracy: 35)
        let saved = JellyfinSeriesAudioChoices(data: data)
        let scope = try XCTUnwrap(JellyfinSeriesAudioChoices.Scope(session: viewer, seriesID: series))
        switch route {
        case .details:
            await current.stopAndWaitForReporting()
        case .nextUp:
            let accepted = await current.confirmJellyfinStopForQueueSelection()
            XCTAssertTrue(accepted)
        case .manualEpisodes:
            guard case .ordinary = await current.stopForEpisodeSwitch(requiring: .confirmedJellyfin) else {
                XCTFail("The exact old stock episode must accept the manual Episodes Stop.")
                return
            }
        }
        if route == .details {
            following.jellyfinSeriesAudioStartup = saved.startup(for: scope, itemID: secondID, sourceID: secondSource)
        } else {
            following.mediaSourceID = nil
            following.jellyfinSeriesAudioStartup = try XCTUnwrap(saved.episodeStartup(from: first, to: following, viewer: viewer))
        }
        let next = NativePlayerSession(request: following)
        defer { next.stop() }
        await next.start()
        next.player.pause()
        XCTAssertEqual(next.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(next.remoteSubtitleTarget?.sourceID, secondSource)
        XCTAssertEqual(next.navigationPosition, 9, accuracy: 1)
        let restoredItem = try XCTUnwrap(next.player.currentItem)
        let restoredGroup = try await audioGroup(in: restoredItem)
        let restoredLanguage = try XCTUnwrap(language(restoredItem.currentMediaSelection.selectedMediaOption(in: restoredGroup)))
        XCTAssertEqual(restoredLanguage, "ja")
        XCTAssertEqual(saved.restored(for: scope, in: next.playbackInformation?.audio ?? []), secondIndex)
        let successorFrequency = try await NativeEpisodeAudioMeter().decodeSelectedPart(of: restoredItem, language: restoredLanguage, time: 9)
        XCTAssertEqual(successorFrequency, 880, accuracy: 35)
        if #available(tvOS 27, *) {
            let live = NativeEpisodeAudioMeter()
            try await live.observe(restoredItem, language: restoredLanguage)
            next.player.play()
            let deadline = ContinuousClock.now + .seconds(5)
            while live.frequency == 0, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
            }
            XCTAssertEqual(live.frequency, 880, accuracy: 65)
            print("Jellyfin decoded track estimates: \(initialFrequency), \(currentFrequency), and \(successorFrequency) Hz. Restored live PCM: \(live.frequency) Hz.")
        }
    }

    func testTVPrimarySeriesSubtitleRestoresTheFullChoiceOnADifferentOrdinalAndRejectsAmbiguity() throws {
        let session = try primarySeriesTestSession()
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: session, seriesID: "series"))
        let earlier = try primarySeriesTestTracks([(8, "eng", "English", false)])
        var saved = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(saved.remember(.track(8), for: scope, in: earlier))
        let reloaded = JellyfinSeriesPrimarySubtitleChoices(data: saved.data)

        let later = try primarySeriesTestTracks([(8, "eng", "English (Forced)", true), (12, "en", "English", false)])
        XCTAssertEqual(reloaded.restored(for: scope, in: later), .track(12))
        let ambiguous = try primarySeriesTestTracks([(8, "eng", "English (Forced)", true),
                                                     (12, "en", "English", false), (17, "eng", "English", false)])
        XCTAssertNil(reloaded.restored(for: scope, in: ambiguous))
        XCTAssertFalse(saved.remember(.track(17), for: scope, in: ambiguous))
        XCTAssertEqual(saved.restored(for: scope, in: later), .track(12))
        let wrongEdition = try primarySeriesTestTracks([(8, "fra", "French", false), (12, "eng", "English (Forced)", true)])
        XCTAssertNil(reloaded.restored(for: scope, in: wrongEdition))
        let duplicateOrdinal = try primarySeriesTestTracks([(12, "en", "English", false), (12, "fra", "French", false)])
        XCTAssertNil(reloaded.restored(for: scope, in: duplicateOrdinal))
    }

    func testTVPrimariesMapNativeOptionsOnlyToTheExactUnambiguousEmbeddedSourceTrack() throws {
        let native = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "fr", title: "French"))
        var provider = try primarySeriesTestTracks([
            (8, "fra", "French", false), (23, "fre", "French", false), (25, "fr", "French (Forced)", true),
        ])
        provider[0].isExternal = true
        XCTAssertEqual(JellyfinSeriesPrimarySubtitleChoices.matchingEmbeddedTrack(native, in: provider), 23)
        provider += try primarySeriesTestTracks([(39, "fr", "French", false)])
        XCTAssertNil(JellyfinSeriesPrimarySubtitleChoices.matchingEmbeddedTrack(native, in: provider))
        XCTAssertNil(JellyfinSeriesPrimarySubtitleChoices.matchingEmbeddedTrack(native, in: Array(provider.prefix(1))))
    }

    func testTVPrimarySeriesSubtitleKeepsOffScopedToTheExactViewerServerAndSeries() throws {
        let session = try primarySeriesTestSession()
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: session, seriesID: "series"))
        var saved = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(saved.remember(.off, for: scope, in: []))
        XCTAssertFalse(saved.remember(.automatic, for: scope, in: []))
        let restored = JellyfinSeriesPrimarySubtitleChoices(data: saved.data)
        XCTAssertEqual(restored.restored(for: scope, in: []), .off)
        let otherViewer = try primarySeriesTestSession(user: "guest")
        let otherHost = try primarySeriesTestSession(host: "second.fixture.invalid")
        for (account, series) in [(session, "another-series"), (otherViewer, "series"), (otherHost, "series")] {
            let unrelated = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: account, seriesID: series))
            XCTAssertNil(restored.restored(for: unrelated, in: []))
        }
    }

    func testTVPrimarySeriesSubtitleRestoresUntypedCaptionsByTheirExactUniqueTitle() throws {
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: primarySeriesTestSession(), seriesID: "series"))
        let before = try primarySeriesTestTracks([(4, nil, " Essentials ", false)])
        var saved = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(saved.remember(.track(4), for: scope, in: before))
        let after = try primarySeriesTestTracks([(4, nil, "Other", false), (61, "und", "ESSENTIALS", false)])
        XCTAssertEqual(saved.restored(for: scope, in: after), .track(61))
        let withoutKnownTitle = try primarySeriesTestTracks([(4, nil, "Wrong", false)])
        XCTAssertNil(saved.restored(for: scope, in: withoutKnownTitle))
    }

    func testTVPrimarySeriesSubtitleStartupResolvesOnlyTheAuthorizedExactSourceAndLeavesExplicitChoices() throws {
        let session = try primarySeriesTestSession()
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: session, seriesID: "series"))
        let earlier = try primarySeriesTestTracks([(8, "eng", "English", false)])
        var saved = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(saved.remember(.track(8), for: scope, in: earlier))
        let startup = try XCTUnwrap(saved.startup(for: scope))
        let item = try JSONDecoder().decode(MediaItem.self, from: Data("""
        {"Id":"episode","Name":"Episode","Type":"Episode","SeriesId":"series"}
        """.utf8))
        var request = PlaybackRequest(title: item.name, itemID: item.id, serverURL: session.baseURL, userID: session.userID,
                                      authorization: session.authorization, accessToken: session.token, usesJellyfinEDL: true,
                                      mediaSourceID: "episode", isEpisode: true, serverKind: .jellyfin,
                                      episodeContext: PlaybackEpisodeContext(item: item))
        let both: [(Int, String, String, Bool)] = [(8, "eng", "English Forced", true), (12, "en", "English", false)]
        func stream(source: String = "episode", method: String = "DirectPlay",
                    entries: [(Int, String, String, Bool)], externalIDs: [Int] = [8, 12]) throws -> PlaybackServer.Stream {
            let streams = entries.map { index, language, title, forced in
                ["Type": "Subtitle", "Index": index, "Title": title, "Language": language, "Codec": "srt",
                 "IsForced": forced, "IsExternal": true] as [String: Any]
            }
            let sourceData = try JSONSerialization.data(withJSONObject: ["Container": "mp4", "MediaStreams": streams])
            let sourceInfo = try JSONDecoder().decode(PlaybackInformation.Source.self, from: sourceData)
            return .init(url: session.baseURL.appending(path: "video.mp4"), sourceID: source, sessionID: "session",
                         liveStreamID: nil, runtime: 30, method: method,
                         externalSubtitles: externalIDs.map { .init(id: $0, title: "Caption") },
                         information: .init(method: method, source: sourceInfo))
        }
        let direct = try stream(entries: both)
        XCTAssertEqual(startup.resolve(for: request, in: direct)?.selection, .external(12))
        XCTAssertNil(startup.resolve(for: request, in: try stream(source: "other-edition", entries: both)))
        XCTAssertNil(startup.resolve(for: request, in: try stream(method: "Transcode", entries: both)))
        XCTAssertNil(startup.resolve(for: request, in: try stream(entries: both, externalIDs: [8])))
        XCTAssertNil(startup.resolve(for: request, in: try stream(entries: both + [(21, "eng", "English", false)])))
        XCTAssertNil(startup.resolve(for: request, in: try stream(entries: Array(both.prefix(1)))))
        var explicit = PlaybackTrackSelection()
        explicit.changeSource(to: "episode")
        explicit.subtitles = .track(8)
        request.trackSelection = explicit
        XCTAssertNil(startup.resolve(for: request, in: direct))
        explicit.subtitles = .off
        request.trackSelection = explicit
        XCTAssertNil(startup.resolve(for: request, in: direct))
        request.trackSelection = nil
        request.serverKind = .emby
        XCTAssertNil(startup.resolve(for: request, in: direct))
        request.serverKind = .jellyfin
        request.episodeContext = nil
        XCTAssertNil(startup.resolve(for: request, in: direct))
        request.episodeContext = PlaybackEpisodeContext(item: item)

        XCTAssertTrue(saved.remember(.off, for: scope, in: []))
        let off = try XCTUnwrap(saved.startup(for: scope))
        XCTAssertEqual(off.resolve(for: request, in: direct)?.selection, .off)
        let anotherViewer = try primarySeriesTestSession(user: "someone-else")
        let anotherScope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: anotherViewer, seriesID: "series"))
        XCTAssertNil(saved.startup(for: anotherScope))
    }

    func testTVJellyfinNextUpPrefersTheExactSessionChoiceAndFallsBackWithinViewerSeriesScope() throws {
        let session = try primarySeriesTestSession()
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: session, seriesID: "series"))
        func request(_ itemID: String, series: String = "series", viewer: ServerSession) throws -> PlaybackRequest {
            let json = """
            {"Id":"\(itemID)","Name":"Episode","Type":"Episode","SeriesId":"\(series)"}
            """
            let item = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
            return PlaybackRequest(title: item.name, itemID: item.id, serverURL: viewer.baseURL, userID: viewer.userID,
                                   authorization: viewer.authorization, accessToken: viewer.token, usesJellyfinEDL: true,
                                   mediaSourceID: itemID, isEpisode: true, deviceID: viewer.deviceID, serverKind: viewer.kind,
                                   accountID: viewer.accountID, episodeContext: PlaybackEpisodeContext(item: item))
        }
        let current = try request("old", viewer: session)
        let next = try request("next", viewer: session)
        var choices = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(choices.remember(.track(71), for: scope,
                                      in: try primarySeriesTestTracks([(71, "fra", "French Dialogue", false)])))
        let explicit = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "eng", title: "English Dialogue"))
        func stream(ambiguous: Bool = false) throws -> PlaybackServer.Stream {
            var entries: [[String: Any]] = [
                ["Type": "Subtitle", "Index": 23, "Language": "eng", "Title": "English Forced", "IsForced": true],
                ["Type": "Subtitle", "Index": 37, "Language": "en", "Title": "English Dialogue"],
                ["Type": "Subtitle", "Index": 81, "Language": "fra", "Title": "French Dialogue"],
            ]
            if ambiguous { entries.append(["Type": "Subtitle", "Index": 43, "Language": "en", "Title": "English Dialogue"]) }
            for index in entries.indices {
                entries[index]["IsExternal"] = true
                entries[index]["Codec"] = "srt"
            }
            let data = try JSONSerialization.data(withJSONObject: ["Container": "mp4", "MediaStreams": entries])
            let information = try JSONDecoder().decode(PlaybackInformation.Source.self, from: data)
            return .init(url: session.baseURL.appending(path: "video.mp4"), sourceID: "next", sessionID: "next-session",
                         liveStreamID: nil, runtime: 30, method: "DirectPlay",
                         externalSubtitles: information.tracks.map { .init(id: $0.id, title: $0.title ?? "Caption") },
                         information: .init(method: "DirectPlay", source: information))
        }

        let live = try XCTUnwrap(choices.episodeStartup(from: current, to: next, viewer: session, carrying: .track(explicit)))
        let native = try stream()
        XCTAssertEqual(live.resolve(for: next, in: native)?.selection, .external(37))
        XCTAssertEqual(live.resolve(for: next, in: native)?.carriesChoice, true)
        let duplicate = try stream(ambiguous: true)
        XCTAssertEqual(live.resolve(for: next, in: duplicate)?.selection, .external(81))
        XCTAssertEqual(live.resolve(for: next, in: duplicate)?.carriesChoice, false)

        let off = try XCTUnwrap(choices.episodeStartup(from: current, to: next, viewer: session, carrying: .off))
        XCTAssertEqual(off.resolve(for: next, in: native)?.selection, .off)
        XCTAssertEqual(off.resolve(for: next, in: native)?.carriesChoice, true)
        let saved = try XCTUnwrap(choices.episodeStartup(from: current, to: next, viewer: session, carrying: nil))
        XCTAssertEqual(saved.resolve(for: next, in: native)?.selection, .external(81))
        XCTAssertEqual(saved.resolve(for: next, in: native)?.carriesChoice, false)

        let stranger = try primarySeriesTestSession(user: "other-viewer")
        let outsideViewer = try request("next", viewer: stranger)
        let outsideSeries = try request("next", series: "another-series", viewer: session)
        XCTAssertNil(choices.episodeStartup(from: current, to: outsideViewer, viewer: session, carrying: .off))
        XCTAssertNil(choices.episodeStartup(from: current, to: outsideSeries, viewer: session, carrying: .off))
        XCTAssertNil(choices.episodeStartup(from: current, to: current, viewer: session, carrying: .off))
    }

    @MainActor
    func testAppleTVStockJellyfinNextUpChoiceRemapsAfterTheRealOldSourceStops() async throws {
        try await verifyStockJellyfinEpisodeSubtitleSwitch(requiresManualStop: false)
    }

    @MainActor
    func testAppleTVStockJellyfinManualEpisodeRemapsTheVerifiedLiveChoiceAfterStop() async throws {
        try await verifyStockJellyfinEpisodeSubtitleSwitch(requiresManualStop: true)
    }

    @MainActor
    private func verifyStockJellyfinEpisodeSubtitleSwitch(requiresManualStop: Bool) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let rawAddress = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_URL"], let address = URL(string: rawAddress),
              address.host == "127.0.0.1", let user = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_USER"],
              let password = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_PASSWORD"],
              let firstID = env["MOONFIN_TV_PRIMARY_SERIES_FIRST_ID"], let firstSource = env["MOONFIN_TV_PRIMARY_SERIES_FIRST_SOURCE"],
              let secondID = env["MOONFIN_TV_PRIMARY_SERIES_SECOND_ID"], let secondSource = env["MOONFIN_TV_PRIMARY_SERIES_SECOND_SOURCE"]
        else { throw XCTSkip("Run with the authorized stock Jellyfin two-episode caption fixture.") }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: "fixture-stock-series-next-up-caption-tv")
        let server = MediaServer(session: viewer)
        func request(itemID: String, sourceID: String) async throws -> PlaybackRequest {
            let episode = try await server.item(itemID)
            return .init(title: episode.name, itemID: itemID, serverURL: address, userID: viewer.userID,
                         authorization: viewer.authorization, accessToken: viewer.token, usesJellyfinEDL: true,
                         mediaSourceID: sourceID, runtimeTicks: episode.runtimeTicks, isEpisode: true, deviceID: viewer.deviceID,
                         serverKind: .jellyfin, accountID: viewer.accountID, episodeContext: PlaybackEpisodeContext(item: episode))
        }

        let original = try await request(itemID: firstID, sourceID: firstSource)
        var following = try await request(itemID: secondID, sourceID: secondSource)
        let current = NativePlayerSession(request: original)
        defer { current.stop() }
        await current.start()
        current.player.pause()
        XCTAssertEqual(current.navigationPosition, 6, accuracy: 1)
        let tracks = try XCTUnwrap(current.playbackInformation?.subtitles)
        let full = try XCTUnwrap(tracks.first { track in
            track.isExternal == true && !track.isForced && track.language == "eng"
        })
        let nativeFrench = try XCTUnwrap(tracks.first { $0.isExternal == false })
        let seriesID = try XCTUnwrap(original.episodeContext?.seriesID)
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: viewer, seriesID: seriesID))
        var preferences = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(preferences.remember(.track(nativeFrench.id), for: scope, in: tracks))
        current.selectExternalSubtitle(full.id, explicitly: true)
        let deadline = ContinuousClock.now + .seconds(10)
        while current.subtitleText != "Series full caption 1", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(current.subtitleText, "Series full caption 1")
        let currentExplicit = try XCTUnwrap(current.episodeTrackSelection.subtitle)
        let carrying: PlaybackEpisodeTrackSelection.Subtitle?
        if requiresManualStop {
            let stopped = await current.stopForEpisodeSwitch(requiring: .confirmedJellyfin)
            guard case .ordinary(let tracks) = stopped else {
                XCTFail("The exact playing stock source must acknowledge Stop before returning its caption.")
                return
            }
            XCTAssertEqual(tracks.subtitle, currentExplicit)
            carrying = tracks.subtitle
        } else {
            let accepted = await current.confirmJellyfinStopForQueueSelection()
            XCTAssertTrue(accepted)
            carrying = currentExplicit
        }

        following.jellyfinSeriesPrimarySubtitleStartup = try XCTUnwrap(
            preferences.episodeStartup(from: original, to: following, viewer: viewer, carrying: carrying)
        )
        let successor = NativePlayerSession(request: following)
        defer { successor.stop() }
        await successor.start()
        successor.player.pause()
        let captionDeadline = ContinuousClock.now + .seconds(10)
        while successor.subtitleText != "Series full caption 2", ContinuousClock.now < captionDeadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(successor.subtitleText, "Series full caption 2")
        XCTAssertEqual(successor.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(successor.remoteSubtitleTarget?.sourceID, secondSource)
        XCTAssertEqual(successor.navigationPosition, 9, accuracy: 1)
        XCTAssertNotEqual(successor.selectedExternalSubtitle, full.id)
        XCTAssertEqual(successor.episodeTrackSelection.subtitle, currentExplicit)
    }

    @MainActor
    func testAppleTVStockJellyfinEpisodeStartsSavedPrimarySubtitleAgainstTheExactNativeSource() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let rawAddress = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_URL"], let address = URL(string: rawAddress),
              address.host == "127.0.0.1", let user = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_USER"],
              let password = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_PASSWORD"],
              let itemID = env["MOONFIN_TV_PRIMARY_SERIES_SECOND_ID"], let source = env["MOONFIN_TV_PRIMARY_SERIES_SECOND_SOURCE"],
              let series = env["MOONFIN_TV_PRIMARY_SERIES_SERIES"] else {
            throw XCTSkip("Run with the authorized two-episode stock Jellyfin caption fixture.")
        }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: "fixture-stock-series-caption-startup-tv")
        let episode = try await MediaServer(session: viewer).item(itemID)
        XCTAssertEqual(episode.seriesID, series)
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: viewer, seriesID: series))
        var request = PlaybackRequest(title: episode.name, itemID: itemID, serverURL: address,
                                      userID: viewer.userID, authorization: viewer.authorization, accessToken: viewer.token,
                                      usesJellyfinEDL: true, mediaSourceID: source, runtimeTicks: episode.runtimeTicks,
                                      isEpisode: true, deviceID: viewer.deviceID,
                                      serverKind: .jellyfin, accountID: viewer.accountID,
                                      episodeContext: PlaybackEpisodeContext(item: episode))

        // Exercise AVKit automatic French selection first so the Off assertion is observable.
        let automatic = NativePlayerSession(request: request)
        automatic.player.setMediaSelectionCriteria(.init(preferredLanguages: ["fr"],
                                                          preferredMediaCharacteristics: []), forMediaCharacteristic: .legible)
        await automatic.start()
        automatic.player.pause()
        let automaticItem = try XCTUnwrap(automatic.player.currentItem)
        let automaticGroup = try await automaticItem.asset.loadMediaSelectionGroup(for: .legible)
        let baselineGroup = try XCTUnwrap(automaticGroup)
        XCTAssertNotNil(automaticItem.currentMediaSelection.selectedMediaOption(in: baselineGroup))
        XCTAssertEqual(automatic.navigationPosition, 9, accuracy: 1)
        let knownTracks = try XCTUnwrap(automatic.playbackInformation?.subtitles)
        let french = try XCTUnwrap(knownTracks.first { $0.isExternal == false })
        automatic.stop()

        var choices = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(choices.remember(.off, for: scope, in: []))
        request.jellyfinSeriesPrimarySubtitleStartup = choices.startup(for: scope)
        let off = NativePlayerSession(request: request)
        defer { off.stop() }
        off.player.setMediaSelectionCriteria(.init(preferredLanguages: ["fr"],
                                                    preferredMediaCharacteristics: []), forMediaCharacteristic: .legible)
        await off.start()
        off.player.pause()
        let exactItem = try XCTUnwrap(off.player.currentItem)
        let group = try await exactItem.asset.loadMediaSelectionGroup(for: .legible)
        XCTAssertNil(exactItem.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(group)))
        XCTAssertNil(off.selectedExternalSubtitle)
        XCTAssertEqual(off.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(off.remoteSubtitleTarget?.sourceID, source)
        XCTAssertEqual(off.navigationPosition, 9, accuracy: 1)
        off.stop()

        XCTAssertTrue(choices.remember(.track(french.id), for: scope, in: knownTracks))
        request.jellyfinSeriesPrimarySubtitleStartup = choices.startup(for: scope)
        let native = NativePlayerSession(request: request)
        defer { native.stop() }
        native.player.appliesMediaSelectionCriteriaAutomatically = false
        await native.start()
        native.player.pause()
        let playerItem = try XCTUnwrap(native.player.currentItem)
        let nativeGroup = try await playerItem.asset.loadMediaSelectionGroup(for: .legible)
        let selected = playerItem.currentMediaSelection.selectedMediaOption(in: try XCTUnwrap(nativeGroup))
        let language = try XCTUnwrap(selected?.extendedLanguageTag ?? selected?.locale?.identifier)
        XCTAssertEqual(Locale.Language(identifier: language).languageCode?.identifier, "fr")
        XCTAssertEqual(native.playbackInformation?.methodTitle, "Direct Play")
        XCTAssertEqual(native.navigationPosition, 9, accuracy: 1)
    }

    private actor SavedSubtitleSearchTransport {
        let holdResults: Bool
        var started: [String] = []
        var completed: [String] = []

        init(holdResults: Bool = false) {
            self.holdResults = holdResults
        }

        func send(_ request: URLRequest) async throws -> Data {
            guard request.httpMethod == "GET",
                  request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture-token\"") == true,
                  let path = request.url?.path else { throw MediaServerError.http(403) }
            switch path {
            case "/Users/Me":
                return Data(#"{"Id":"viewer","Policy":{"EnableSubtitleManagement":true}}"#.utf8)
            case "/Users/viewer/Items/feature":
                return Data(#"{"Id":"feature","MediaType":"Video","MediaSources":[{"Id":"feature"},{"Id":"alternate"}]}"#.utf8)
            case "/Users/viewer/Items/alternate":
                return Data(#"{"Id":"alternate","MediaType":"Video","MediaSources":[{"Id":"alternate"}]}"#.utf8)
            default:
                guard path.hasPrefix("/Items/alternate/RemoteSearch/Subtitles/"),
                      let language = request.url?.lastPathComponent else { throw MediaServerError.http(404) }
                started.append(language)
                if holdResults { try await Task.sleep(for: .seconds(3)) }
                if language == "spa" { throw MediaServerError.http(503) }
                if language == "ger" {
                    for _ in 0..<50 {
                        if completed.contains("fre") { break }
                        try await Task.sleep(for: .milliseconds(10))
                    }
                }
                completed.append(language)
                return language == "ger" ? Data(#"[{"Id":"german"}]"#.utf8) : Data(#"[{"Id":"french"}]"#.utf8)
            }
        }
    }

    private func savedSubtitleSearchClient(using transport: SavedSubtitleSearchTransport) throws -> RemoteSubtitleDownloadClient {
        let address = try XCTUnwrap(URL(string: "https://fixture.invalid"))
        let session = ServerSession(baseURL: address, serverName: "Fixture", kind: .jellyfin, userID: "viewer", userName: "Viewer",
                                    token: "fixture-token", deviceID: "fixture-device")
        return .init(server: MediaServer(session: session), itemID: "alternate", sourceID: "alternate", jellyfinEditionParentID: "feature",
                     transport: { try await transport.send($0) })
    }

    func testSavedSubtitleDownloadLanguagesNormalizeInSelectionOrderAndCapAtFive() {
        let languages = JellyfinSavedSubtitleSearchLanguages.selected(in: " ger, fra, DEU , ,invalid,en,fin,ara,jpn")
        XCTAssertEqual(languages, ["deu", "fra", "eng", "fin", "ara"])
        XCTAssertEqual(JellyfinSavedSubtitleSearchLanguages.requestCodes(for: languages), ["ger", "fre", "eng", "fin", "ara"])
        XCTAssertEqual(JellyfinSavedSubtitleSearchLanguages.selected(in: "   "), [])
        XCTAssertTrue(JellyfinSavedSubtitleSearchLanguages.choices.contains("sqi"))
    }

    func testSavedSubtitleSearchStartsAuthorizedRequestsInParallelAndReturnsPickerOrder() async throws {
        let transport = SavedSubtitleSearchTransport()
        let client = try savedSubtitleSearchClient(using: transport)
        let results = try await client.searchSavedLanguages(["ger", "fre", "spa"])
        XCTAssertEqual(results.map(\.id), ["german", "french"])
        let started = await transport.started
        let completed = await transport.completed
        XCTAssertEqual(Set(started), ["ger", "fre", "spa"])
        XCTAssertEqual(completed, ["fre", "ger"])
    }

    func testSavedSubtitleSearchCancellationDiscardedLateResults() async throws {
        let transport = SavedSubtitleSearchTransport(holdResults: true)
        let client = try savedSubtitleSearchClient(using: transport)
        let task = Task { try await client.searchSavedLanguages(["ger", "fre"]) }
        for _ in 0..<50 {
            if await transport.started.count == 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let started = await transport.started
        XCTAssertEqual(Set(started), ["ger", "fre"])
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("A cancelled batch must discard its results.")
        } catch is CancellationError {
        }
    }

    // Translated from the pinned remoteSubtitleLanguage tests and the native search language list.
    func testAutomaticPreplaySubtitleSearchLanguageUsesSupportedViewerAndEditionLanguages() {
        func initial(_ preferred: String?, _ subtitles: [String], _ audio: [String]) -> String {
            RemoteSubtitleSearchLanguages.initialLanguage(preferred: preferred, subtitleLanguages: subtitles, audioLanguages: audio)
        }

        XCTAssertEqual(initial(" DeU ", ["fra"], ["jpn"]), "ger")
        XCTAssertEqual(initial(" fr_CA ", ["eng"], ["jpn"]), "fre")
        XCTAssertEqual(initial("zh-Hant", ["eng"], ["jpn"]), "chi")
        for preference in [nil, "", " AuTo ", " NoNe ", "invalid-language", "sqi"] {
            XCTAssertEqual(initial(preference, ["", "und", "fra", "spa"], ["jpn"]), "fre")
        }
        XCTAssertEqual(initial(nil, ["spa", "fra"], ["jpn"]), "spa")
        XCTAssertEqual(initial(nil, ["und", "zxx"], ["ind", "jpn"]), "ind")
        XCTAssertEqual(initial(nil, [], ["und", "jpn", "fra"]), "jpn")
        XCTAssertEqual(initial(nil, ["mul", "sqi"], ["mis", "not-a-language"]), "eng")
    }

    func testPreplaySubtitleRefreshRemapsOnlyUniqueSameEditionAudioMetadata() throws {
        func tracks(_ entries: [(Int, String, String)]) throws -> [PlaybackInformation.Track] {
            let streams = entries.map { index, language, title in
                ["Type": "Audio", "Index": index, "Language": language, "DisplayTitle": title,
                 "Codec": "aac", "Channels": 1] as [String: Any]
            }
            let data = try JSONSerialization.data(withJSONObject: streams)
            return try JSONDecoder().decode(PlaybackInformation.MediaStreams.self, from: data).tracks
        }

        let before = try tracks([(3, "eng", "English"), (5, "jpn", "Japanese")])
        let after = try tracks([(5, "eng", "English"), (6, "jpn", "Japanese")])
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "edition")
        selection.audioIndex = 5
        selection.subtitles = .track(1)

        var exact = selection
        exact.refreshAudioIndex(for: "edition", before: before, after: after)
        XCTAssertEqual(exact.audioIndex, 6)
        XCTAssertEqual(exact.subtitles, .track(1))

        let ambiguous = try tracks([(5, "eng", "English"), (6, "jpn", "Japanese"), (8, "jpn", "Japanese")])
        for refreshed in [ambiguous, Array(after.prefix(1))] {
            var unconfirmed = selection
            unconfirmed.refreshAudioIndex(for: "edition", before: before, after: refreshed)
            XCTAssertNil(unconfirmed.audioIndex)
            let playback = try XCTUnwrap(unconfirmed.validated(for: "edition", audio: refreshed.map(\.id), subtitles: [1]))
            XCTAssertNil(playback.audioIndex)
            XCTAssertEqual(playback.subtitles, .track(1))
        }

        selection.refreshAudioIndex(for: "other-edition", before: before, after: after)
        XCTAssertEqual(selection.audioIndex, 5)
    }

    @MainActor
    func testSeedAppleTVStockJellyfinPreplaySubtitleViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_URL"],
              let address = URL(string: value), address.host == "127.0.0.1",
              let username = environment["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_USER"],
              let password = environment["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_PASSWORD"],
              let userID = environment["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_USER_ID"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin subtitle fixture.")
        }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: username, password: password,
                                                  deviceID: "fixture-preplay-remote-subtitles-tv")
        XCTAssertEqual(viewer.userID, userID)
        try seedAccount(viewer)
    }

    @MainActor
    func testPlayingEditionDownloadPreservesTheEditedNativeItemAndItsJapaneseAudio() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_TV_INPLAYER_REMOTE_SUBTITLE_MODE"] == "native-item",
              let rawAddress = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_URL"], let address = URL(string: rawAddress),
              address.host == "127.0.0.1",
              let user = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_USER"],
              let password = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_PASSWORD"],
              let itemID = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_ITEM"],
              let sourceID = env["MOONFIN_TV_PREPLAY_REMOTE_SUBTITLE_SOURCE"] else {
            throw XCTSkip("Run with the stock Jellyfin exact edition and subtitle provider.")
        }
        let account = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: "fixture-stock-edition-audio-tv")
        let movie = try await MediaServer(session: account).item(itemID)
        let player = NativePlayerSession(request: PlaybackRequest(
            title: movie.name, itemID: movie.id, serverURL: address, userID: account.userID,
            authorization: account.authorization, accessToken: account.token, usesJellyfinEDL: true,
            mediaSourceID: sourceID, runtimeTicks: movie.runtimeTicks, deviceID: account.deviceID,
            serverKind: .jellyfin, accountID: account.accountID
        ))
        defer { player.stop() }
        await player.start()
        player.player.pause()
        let playingItem = try XCTUnwrap(player.player.currentItem)
        let target = try XCTUnwrap(player.remoteSubtitleTarget)
        XCTAssertEqual(target.sourceID, sourceID)
        XCTAssertEqual(player.navigationPosition, 7, accuracy: 1)
        let selectionDeadline = ContinuousClock.now + .seconds(8)
        while player.audioTracks.count < 2, ContinuousClock.now < selectionDeadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        let japanese = try XCTUnwrap(player.audioTracks.first { $0.languageTag?.hasPrefix("ja") == true })
        player.selectAudioTrack(japanese.id)
        XCTAssertEqual(player.selectedAudioTrack, japanese.id)
        let client = try XCTUnwrap(player.remoteSubtitleClient(for: target))
        let results = try await client.search(language: "fre")
        let match = try XCTUnwrap(results.first { $0.label == "Moonfin integration French subtitle" },
                                  "Stock only offers this result for the authorized Video of the playing edition.")
        let selection = try await client.download(match) { player.remoteSubtitleTarget == target }
        let installed = try XCTUnwrap(selection)
        XCTAssertTrue(installed.track.serverPath?.hasSuffix(".fra.srt") == true)
        XCTAssertTrue(player.selectDownloadedSubtitle(installed, for: target))
        let cueDeadline = ContinuousClock.now + .seconds(12)
        while player.subtitleText != "Sous-titre de Jellyfin", ContinuousClock.now < cueDeadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(player.subtitleText, "Sous-titre de Jellyfin")
        XCTAssertTrue(player.player.currentItem === playingItem)
        XCTAssertEqual(player.remoteSubtitleTarget, target)
        XCTAssertEqual(player.selectedAudioTrack, japanese.id)
        XCTAssertEqual(player.navigationPosition, 7, accuracy: 1)
    }

    @MainActor
    func testSeedAppleTVStockJellyfinIntroViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_TV_INTRO_SEED"] == "1",
              let address = environment["MOONFIN_TV_INTRO_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", address.port != nil,
              let password = environment["MOONFIN_TV_INTRO_PASSWORD"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin Intro fixture.")
        }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: "viewer",
                                                  password: password, deviceID: "fixture-stock-intro-tv")
        try seedAccount(viewer)
        let defaults = UserDefaults.standard
        if environment["MOONFIN_TV_INTRO_CASE"]?.contains("autohide") == true {
            defaults.removeObject(forKey: "playback.mediaSegmentAutoHide")
        }
        var cinema = CinemaModePreferences(data: defaults.data(forKey: CinemaModePreferences.storageKey) ?? Data())
        cinema.set(CinemaModeOptions(enabled: false), for: viewer.accountID)
        defaults.set(cinema.data, forKey: CinemaModePreferences.storageKey)
    }

    @MainActor
    func testSeedAppleTVCinemaViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_TV_CINEMA_SEED"] == "1",
              let address = environment["MOONFIN_TV_CINEMA_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", address.port != nil else {
            throw XCTSkip("Seed only the authenticated, disposable Apple TV Cinema Mode fixture.")
        }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: "viewer",
                                                  password: environment["MOONFIN_TV_CINEMA_PASSWORD"] ?? "",
                                                  deviceID: "fixture-cinema-tv")
        XCTAssertEqual(viewer.userName.lowercased(), "viewer")
        try seedAccount(viewer)

        let defaults = UserDefaults.standard
        var cinema = CinemaModePreferences(data: defaults.data(forKey: CinemaModePreferences.storageKey) ?? Data())
        cinema.set(CinemaModeOptions(skipButton: environment["MOONFIN_TV_CINEMA_SKIP_DISABLED"] != "1"),
                   for: viewer.accountID)
        defaults.set(cinema.data, forKey: CinemaModePreferences.storageKey)
    }

    @MainActor
    func testSeedAppleTVJellyfinSeerrRequestSortViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_TV_SEERR_REQUEST_SORT_FIXTURE"] == "1",
              let address = environment["MOONFIN_SEERR_REQUEST_MANAGEMENT_FIXTURE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", address.port != nil else {
            throw XCTSkip("Seed only the authenticated, disposable Apple TV Seerr Requests sort fixture.")
        }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: "viewer", password: "",
                                                  deviceID: "fixture-seerr-requests-tv")
        XCTAssertEqual(viewer.userID, "viewer")
        try seedAccount(viewer)
    }

    @MainActor
    func testSeedAppleTVJellyfinSeerrBrowseFiltersViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_TV_SEERR_BROWSE_FILTERS_FIXTURE"] == "1",
              let address = environment["MOONFIN_SEERR_RECENT_DISCOVER_FIXTURE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", address.port != nil else {
            throw XCTSkip("Seed only the authenticated, disposable Apple TV Discover Browse fixture.")
        }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: "viewer", password: "",
                                                  deviceID: "fixture-discover-browse-tv")
        XCTAssertEqual(viewer.userID, "viewer")
        try seedAccount(viewer)
    }

    @MainActor
    func testSeedAppleTVJellyfinSeerrManagedRailViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_TV_SEERR_MANAGED_RAIL_FIXTURE"] == "1",
              let address = environment["MOONFIN_SEERR_RECENT_DISCOVER_FIXTURE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", address.port != nil else {
            throw XCTSkip("Seed only the authenticated, disposable Apple TV Discover managed rail fixture.")
        }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: "viewer", password: "",
                                                  deviceID: "fixture-discover-managed-rail-tv")
        XCTAssertEqual(viewer.userID, "viewer")
        try seedAccount(viewer)
        let scope = try XCTUnwrap(SeerrDiscoverShelfScope(account: SeerrAccountScope(session: viewer, companion: nil),
                                                        userID: 31))
        var preferences = SeerrDiscoverShelfPreferences()
        for shelf in SeerrDiscoverShelf.allCases {
            preferences.setEnabled(false, shelf: shelf, for: scope)
        }
        UserDefaults.standard.set(preferences.data, forKey: SeerrDiscoverShelfPreferences.storageKey)
    }

    @MainActor
    func testSeedAppleTVJellyfinCalendarAgendaViewer() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_AGENDA_FIXTURE_URL"],
              let address = URL(string: value), address.host == "127.0.0.1", address.port != nil else {
            throw XCTSkip("Seed only the disposable Apple TV Agenda fixture.")
        }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: "viewer", password: "",
                                                  deviceID: "fixture-calendar-agenda-tv")
        XCTAssertEqual(viewer.userID, "viewer")
        try seedAccount(viewer)
        UserDefaults.standard.set(ReleaseCalendarDisplay.agenda.rawValue, forKey: "calendarDisplay")
    }

    @MainActor
    func testSeedAppleTVJellyfinTitleVersionsViewer() async throws {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_TITLE_VERSIONS"],
              let address = URL(string: value), address.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the authenticated Jellyfin title editions fixture.")
        }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: "viewer", password: "",
                                                  deviceID: "fixture-title-versions-tv")
        XCTAssertEqual(viewer.userID, "viewer")
        try seedAccount(viewer)
    }

    @MainActor
    func testSeedAppleTVJellyfinPlaylistViewer() async throws {
        try seedAccount(try await signInToTVPlaylistFixture())
    }

    @MainActor
    func testSeedAppleTVStockPlaylistRemovalViewerAndRevokeStaleProfile() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let origin = fixture["MOONFIN_PLAYLIST_REMOVAL_URL"],
              let url = URL(string: origin), url.host == "127.0.0.1",
              let key = fixture["MOONFIN_PLAYLIST_REMOVAL_KEY"],
              let username = fixture["MOONFIN_PLAYLIST_REMOVAL_USER"],
              let password = fixture["MOONFIN_PLAYLIST_REMOVAL_PASSWORD"],
              let playlistID = fixture["MOONFIN_PLAYLIST_REMOVAL_TARGET"],
              let entryID = fixture["MOONFIN_PLAYLIST_REMOVAL_SECOND"],
              let peerID = fixture["MOONFIN_PLAYLIST_REMOVAL_PEER"],
              let peerToken = fixture["MOONFIN_PLAYLIST_REMOVAL_PEER_TOKEN"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV Edit Playlist fixture.")
        }
        struct Receipt: Decodable {
            let profileReadHeld: Bool
            let confirmedEntries: [String]
            let unexpectedWrites: Int
        }
        func request(_ route: String, post: Bool = false) async throws -> Data {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = post ? "POST" : "GET"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return data
        }
        func receipt() async throws -> Receipt {
            try JSONDecoder().decode(Receipt.self, from: await request("state"))
        }

        let viewer = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: username, password: password,
                                                  deviceID: "fixture-playlist-removal-tv")
        try seedAccount(viewer)
        let accounts = Accounts(demo: false, defaults: .standard)
        try accounts.add(viewer)
        let peer = ServerSession(baseURL: url, serverName: viewer.serverName, kind: .jellyfin, userID: peerID,
                                 userName: "Independent Library Viewer", token: peerToken, deviceID: viewer.deviceID)
        let client = LibraryListsClient(server: MediaServer(session: viewer))
        let lists = try await client.lists(.playlist)
        let playlist = try XCTUnwrap(lists.first { $0.id == playlistID })
        let entries = try await client.entries(in: playlist, kind: .playlist)
        let entry = try XCTUnwrap(entries.first { $0.playlistEntryID == entryID })
        let scope = PlaylistEntryRemoval.Scope(session: viewer, profileRevision: accounts.activeProfileRevision,
                                               playlistID: playlistID)
        let removal = try XCTUnwrap(PlaylistEntryRemoval(scope: scope, playlist: playlist, entry: entry))
        _ = try await request("hold-profile-read", post: true)
        let operation = Task {
            try await client.removePlaylistEntry(removal, from: playlist, whileCurrent: {
                accounts.active == scope.session && accounts.activeProfileRevision == scope.profileRevision
            }, updateEntries: { _ in
                XCTFail("A revoked playlist confirmation must not publish rows into the current profile.")
            })
        }
        defer { operation.cancel() }
        let deadline = ContinuousClock.now + .seconds(8)
        var state = try await receipt()
        while !state.profileReadHeld && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(150))
            state = try await receipt()
        }
        XCTAssertTrue(state.profileReadHeld, "Hold the real stock playlist read before changing the profile.")
        try accounts.add(peer)
        XCTAssertEqual(accounts.active, peer)
        try accounts.add(viewer)
        accounts.remove(peer)
        XCTAssertEqual(accounts.active, viewer)
        XCTAssertNotEqual(accounts.activeProfileRevision, scope.profileRevision)
        _ = try await request("release-profile-read", post: true)
        try await operation.value

        let finished = try await receipt()
        XCTAssertTrue(finished.confirmedEntries.isEmpty)
        XCTAssertEqual(finished.unexpectedWrites, 0)
    }

    func testAppleTVJellyfinManualPlaylistNextKeepsRepeatedOccurrencesSeparate() throws {
        let repeated = PlaybackRequest(title: "Repeat", itemID: "repeat", serverURL: nil, userID: "",
                                       authorization: "", accessToken: "", usesJellyfinEDL: false)
        let finale = PlaybackRequest(title: "Finale", itemID: "finale", serverURL: nil, userID: "",
                                     authorization: "", accessToken: "", usesJellyfinEDL: false)
        var queue = PlaybackQueue(request: repeated)
        queue.append([repeated, repeated, finale], allowRepeats: true)
        let currentPlayback = queue.playbackID
        let oldTarget = try XCTUnwrap(queue.adjacentOccurrence(.next)?.id)
        queue.removeUpcoming(at: IndexSet(integer: 0))
        let currentTarget = try XCTUnwrap(queue.adjacentOccurrence(.next)?.id)
        XCTAssertNotEqual(oldTarget, currentTarget)
        XCTAssertFalse(queue.playAdjacentOccurrence(.next, matching: oldTarget))
        XCTAssertEqual(queue.playbackID, currentPlayback)
        XCTAssertTrue(queue.playAdjacentOccurrence(.next, matching: currentTarget))
        XCTAssertEqual(queue.current.itemID, repeated.itemID)
        XCTAssertNotEqual(queue.playbackID, currentPlayback)
        XCTAssertEqual(queue.upcoming.map(\.itemID), [finale.itemID])
    }

    func testAppleTVJellyfinPlaylistNextUsesChapterBeforeTheExactEligibleTail() {
        let chapters = PlaybackNavigationMetadata(chapters: [
            PlaybackChapter(title: "Opening", start: 0), PlaybackChapter(title: "Last Chapter", start: 64),
        ])
        XCTAssertEqual(chapters.videoNextStep(at: 10, hasNext: true, terminalDuration: nil), .seek(64))
        XCTAssertEqual(chapters.videoNextStep(at: 10, hasNext: false, terminalDuration: 100), .seek(64))
        XCTAssertEqual(chapters.videoNextStep(at: 10, hasNext: false, terminalDuration: nil), .seek(64))
        XCTAssertEqual(chapters.videoNextStep(at: 64, hasNext: true, terminalDuration: nil), .nextOccurrence)
        XCTAssertEqual(chapters.videoNextStep(at: 64, hasNext: false, terminalDuration: 100), .seek(100))
        XCTAssertNil(chapters.videoNextStep(at: 64, hasNext: false, terminalDuration: nil))

        let unchaptered = PlaybackNavigationMetadata()
        XCTAssertEqual(unchaptered.videoNextStep(at: 0, hasNext: false, terminalDuration: 60), .seek(60))
        XCTAssertNil(unchaptered.videoNextStep(at: 0, hasNext: false, terminalDuration: nil))
        XCTAssertNil(unchaptered.videoNextStep(at: 0, hasNext: false, terminalDuration: .infinity))
        XCTAssertNil(unchaptered.videoNextStep(at: 0, hasNext: false, terminalDuration: 0))
    }

    func testAppleTVJellyfinPlaylistPreviousUsesTheChapterGraceAndElapsedWholeSeconds() {
        let chapters = PlaybackNavigationMetadata(chapters: [
            PlaybackChapter(title: "Opening", start: 0), PlaybackChapter(title: "Last Chapter", start: 64),
        ])
        XCTAssertEqual(chapters.videoPreviousStep(at: 66.999, hasPrevious: true), .seek(0))
        XCTAssertEqual(chapters.videoPreviousStep(at: 67, hasPrevious: true), .seek(64))
        XCTAssertEqual(chapters.videoPreviousStep(at: 3, hasPrevious: true), .seek(0))
        XCTAssertEqual(chapters.videoPreviousStep(at: 2.999, hasPrevious: true), .previousOccurrence)
        let unchaptered = PlaybackNavigationMetadata()
        XCTAssertEqual(unchaptered.videoPreviousStep(at: 3.999, hasPrevious: true), .previousOccurrence)
        XCTAssertEqual(unchaptered.videoPreviousStep(at: 4, hasPrevious: true), .seek(0))
        XCTAssertEqual(unchaptered.videoPreviousStep(at: 0, hasPrevious: false), .seek(0))
    }

    func testAppleTVJellyfinManualPlaylistPreviousKeepsRepeatedOccurrencesSeparate() throws {
        let repeated = PlaybackRequest(title: "Repeat", itemID: "repeat", serverURL: nil, userID: "",
                                       authorization: "", accessToken: "", usesJellyfinEDL: false)
        let current = PlaybackRequest(title: "Current", itemID: "current", serverURL: nil, userID: "",
                                      authorization: "", accessToken: "", usesJellyfinEDL: false)
        var queue = PlaybackQueue(request: current, preceding: [repeated, repeated])
        let former = try XCTUnwrap(queue.adjacentOccurrence(.previous)?.id)
        XCTAssertTrue(queue.playPrevious())
        let now = queue.playbackID
        let earlier = try XCTUnwrap(queue.adjacentOccurrence(.previous)?.id)
        XCTAssertNotEqual(former, earlier)
        XCTAssertFalse(queue.playAdjacentOccurrence(.previous, matching: former))
        XCTAssertEqual(queue.playbackID, now)
        XCTAssertTrue(queue.playAdjacentOccurrence(.previous, matching: earlier))
        XCTAssertNil(queue.previous)
        XCTAssertEqual(queue.current.itemID, repeated.itemID)
        XCTAssertEqual(queue.upcoming.map(\.itemID), [repeated.itemID, current.itemID])
    }

    @MainActor
    func testAppleTVJellyfinPlaylistShufflePlanKeepsExactAuthorizedEntries() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_PLAYLIST_WATCHED_PREFIX"] == "1" else {
            throw XCTSkip("Run with the Jellyfin playlist fixture in watched-prefix mode.")
        }
        let viewer = try await signInToTVPlaylistFixture()
        let catalog = CatalogModel(session: viewer)
        let lists = try await LibraryListsClient(server: MediaServer(session: viewer)).lists(.playlist)
        let selected = try XCTUnwrap(lists.first { $0.id == "road-trip" })
        let entries = try await catalog.children(of: selected)
        let opening = "11111111111111111111111111111111"
        let watched = "22222222222222222222222222222222"
        XCTAssertEqual(entries.map(\.id), [watched, opening])
        XCTAssertEqual(entries.first?.userData?.played, true)

        let complete = try await catalog.containerPlayback(for: selected, resume: false, loadedChildren: entries,
                                                          startsAtFirstEntry: true)
        let shuffledCandidates = try XCTUnwrap(complete)
        XCTAssertEqual(shuffledCandidates.kind, .playlist)
        XCTAssertEqual([shuffledCandidates.first.id] + shuffledCandidates.upcoming.map(\.id), [watched, opening])
        XCTAssertEqual(shuffledCandidates.resumeTicks, 0)

        let defaultPlan = try await catalog.containerPlayback(for: selected, resume: true, loadedChildren: entries)
        let ordered = try XCTUnwrap(defaultPlan)
        XCTAssertEqual(ordered.first.id, opening)
        XCTAssertTrue(ordered.upcoming.isEmpty)
    }

    @MainActor
    func testAppleTVJellyfinCollectionKeepsEveryAuthorizedMemberInReleaseOrder() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_COLLECTION_CHRONOLOGY_FIXTURE"] != nil else {
            throw XCTSkip("Run with the Jellyfin Collection Details fixture in chronology mode.")
        }
        let viewer = try await signInToTVPlaylistFixture()
        let lists = try await LibraryListsClient(server: MediaServer(session: viewer)).lists(.collection)
        let collection = try XCTUnwrap(lists.first { $0.id == "cinema-duology" })
        let members = try await CatalogModel(session: viewer).children(of: collection)

        func id(_ number: Int) -> String { String(format: "%032llx", number) }
        let expected = ["11111111111111111111111111111111", "22222222222222222222222222222222"]
            + [102, 101, 103].map(id) + (200..<260).map(id) + [105, 104].map(id)
        XCTAssertEqual(members.map(\.id), expected)
    }

    // The pinned BoxSet Play resolves authorized recursive items, then applies flattened server order.
    @MainActor
    func testAppleTVJellyfinCollectionPlansRecursivePlaybackInFlattenedServerOrder() async throws {
        guard let mode = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_COLLECTION_PLAYBACK_MODE"] else {
            throw XCTSkip("Run with a Jellyfin Collection fixture in fresh or resume mode.")
        }
        let viewer = try await signInToTVPlaylistFixture()
        let catalog = CatalogModel(session: viewer)
        let lists = try await LibraryListsClient(server: MediaServer(session: viewer)).lists(.collection)
        let collection = try XCTUnwrap(lists.first { $0.id == "cinema-duology" })
        let detailsRail = try await catalog.children(of: collection)
        let opening = "11111111111111111111111111111111"
        let episode = "22222222222222222222222222222222"
        let closing = "33333333333333333333333333333333"
        let series = "44444444444444444444444444444444"
        let audio = "55555555555555555555555555555555"
        XCTAssertEqual(detailsRail.map(\.id), [closing, series, opening])

        let result = try await catalog.containerPlayback(for: collection, resume: true, loadedChildren: detailsRail)
        let plan = try XCTUnwrap(result, "The selected Box Set has playable authorized members.")
        let resumes = mode == "resume"
        XCTAssertEqual(plan.first.id, resumes ? episode : opening)
        XCTAssertEqual(plan.resumeTicks, resumes ? 80_000_000 : 0)
        XCTAssertEqual(plan.upcoming.map(\.id), resumes ? [closing, audio] : [episode, closing, audio])
        XCTAssertEqual(plan.upcoming.last?.type, "Audio")
    }

    // A saved order pins only authorized playable members, then appends new leaves in release order.
    @MainActor
    func testAppleTVJellyfinCollectionUsesItsViewerSavedOrderOrServerFallback() async throws {
        guard let mode = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_COLLECTION_ORDER_MODE"] else {
            throw XCTSkip("Run with the authenticated Jellyfin Collection Order fixture.")
        }
        let viewer = try await signInToTVPlaylistFixture()
        let catalog = CatalogModel(session: viewer)
        let lists = try await LibraryListsClient(server: MediaServer(session: viewer)).lists(.collection)
        let collection = try XCTUnwrap(lists.first { $0.id == "cinema-duology" })
        let rail = try await catalog.children(of: collection)
        let opening = "11111111111111111111111111111111"
        let episode = "22222222222222222222222222222222"
        let closing = "33333333333333333333333333333333"
        let audio = "55555555555555555555555555555555"
        XCTAssertEqual(rail.map(\.id), [closing, "44444444444444444444444444444444", opening])
        let result = try await catalog.containerPlayback(for: collection, resume: false, loadedChildren: rail)
        let plan = try XCTUnwrap(result)
        XCTAssertEqual([plan.first.id] + plan.upcoming.map(\.id),
                       mode == "saved" ? [closing, episode, opening, audio] : [opening, episode, closing, audio])
        XCTAssertEqual(plan.resumeTicks, 0)
    }

    @MainActor
    func testAppleTVJellyfinCollectionPlaylistRowKeepsTheAuthorizedSortedPrefixAndSuffix() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_COLLECTION_ROW_MODE"] == "play" else {
            throw XCTSkip("Run with the authenticated Apple TV Collection playlist row fixture.")
        }
        let viewer = try await signInToTVPlaylistFixture()
        let catalog = CatalogModel(session: viewer)
        let lists = try await LibraryListsClient(server: MediaServer(session: viewer)).lists(.collection)
        let collection = try XCTUnwrap(lists.first { $0.id == "cinema-duology" })
        let archive = try XCTUnwrap(lists.first { $0.id == "archive-collection" })
        let archived = try await catalog.children(of: archive)
        let outside = try XCTUnwrap(archived.first)
        let policy = KidsModePolicy(enabled: false)
        let index = try await catalog.jellyfinCollectionPlaylistIndex(for: collection, policy: policy)
        let items = CatalogModel.jellyfinCollectionPlaylistItems(index, sortedBy: .title)
        let opening = "11111111111111111111111111111111"
        let episode = "22222222222222222222222222222222"
        let closing = "33333333333333333333333333333333"
        let audio = "55555555555555555555555555555555"
        XCTAssertEqual(items.map(\.id), [closing, audio, episode, opening])
        let selected = try XCTUnwrap(items.first { $0.id == episode })
        let visibleOrder = [outside.id] + items.map(\.id)
        let result = try await catalog.jellyfinCollectionPlaylistPlayback(for: collection, row: selected,
                                                                        orderedIDs: visibleOrder, resume: false, policy: policy)
        let plan = try XCTUnwrap(result)
        XCTAssertEqual(plan.preceding.map(\.id), [closing, audio])
        XCTAssertEqual(plan.first.id, episode)
        XCTAssertEqual(plan.resumeTicks, 0)
        XCTAssertEqual(plan.upcoming.map(\.id), [opening])
        func request(_ id: String) -> PlaybackRequest {
            PlaybackRequest(title: id, itemID: id, serverURL: viewer.baseURL, userID: viewer.userID,
                            authorization: viewer.authorization, accessToken: viewer.token, usesJellyfinEDL: false,
                            serverKind: .jellyfin, accountID: viewer.accountID)
        }
        let target = request(plan.first.id)
        let prefix = plan.preceding.map { request($0.id) }
        var queue = PlaybackQueue(request: target, preceding: prefix)
        XCTAssertEqual(queue.current.itemID, episode)
        XCTAssertEqual(queue.previous?.itemID, audio)
        let clip = MediaItem(id: "preview", name: "Collection Preview", type: "Trailer", runtimeTicks: 120_000_000)
        let prerolls = CinemaModePlan.requests(from: [clip], before: target, skipButton: true)
        queue = PlaybackQueue(request: queue.current, prerolls: prerolls, preceding: queue.preceding)
        queue.append(plan.upcoming.map { request($0.id) })
        XCTAssertEqual(queue.current.itemID, "preview")
        XCTAssertEqual(queue.preceding.map(\.itemID), [closing, audio])
        XCTAssertTrue(queue.advanceCinemaPreroll(playbackID: queue.playbackID))
        XCTAssertEqual(queue.current.itemID, episode)
        XCTAssertEqual(queue.upcoming.map(\.itemID), [opening])

        let rejected = try await catalog.jellyfinCollectionPlaylistPlayback(for: collection, row: outside,
                                                                          orderedIDs: visibleOrder, resume: false, policy: policy)
        XCTAssertNil(rejected)
    }

    // Pinned Shuffle chooses loaded top-level titles before filtering, with a recursive fallback for one row.
    @MainActor
    func testAppleTVJellyfinCollectionShufflePreparesTheExactCandidateSet() async throws {
        guard let mode = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_COLLECTION_SHUFFLE_MODE"] else {
            throw XCTSkip("Run with the Jellyfin Collection Shuffle fixture.")
        }
        let viewer = try await signInToTVPlaylistFixture()
        let catalog = CatalogModel(session: viewer)
        let lists = try await LibraryListsClient(server: MediaServer(session: viewer)).lists(.collection)
        let listed = try XCTUnwrap(lists.first { $0.id == "cinema-duology" })
        let collection = try await catalog.details(for: listed)
        let detailsRail = try await catalog.children(of: collection)
        let fallback = mode == "recursive-fallback"
        XCTAssertEqual(detailsRail.count, fallback ? 1 : 4)
        XCTAssertEqual(collection.childCount, fallback ? 2 : 4)

        let prepared = try await catalog.containerPlayback(for: collection, resume: false, loadedChildren: detailsRail,
                                                           startsAtFirstEntry: true)
        let plan = try XCTUnwrap(prepared)
        let expectedFirstCandidate = fallback ? "22222222222222222222222222222222" : "11111111111111111111111111111111"
        let expected = Set([expectedFirstCandidate, "33333333333333333333333333333333"])
        XCTAssertEqual(plan.resumeTicks, 0)
        XCTAssertEqual(plan.upcoming.count, 1)
        XCTAssertEqual(Set([plan.first.id] + plan.upcoming.map(\.id)), expected)
    }

    // The selected Movie/Video overrides an earlier resume candidate in the flattened queue.
    @MainActor
    func testAppleTVJellyfinCollectionSelectedVideoKeepsItsBookmarkAndQueueSuffix() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_COLLECTION_PLAYBACK_MODE"] == "selected-member" else {
            throw XCTSkip("Run with the Jellyfin Collection selected member fixture.")
        }
        let viewer = try await signInToTVPlaylistFixture()
        let catalog = CatalogModel(session: viewer)
        let lists = try await LibraryListsClient(server: MediaServer(session: viewer)).lists(.collection)
        let collection = try XCTUnwrap(lists.first { $0.id == "cinema-duology" })
        let rail = try await catalog.children(of: collection)
        let full = try await catalog.containerPlayback(for: collection, resume: false, loadedChildren: rail)
        let queue = try XCTUnwrap(full)
        let precedingMovie = "11111111111111111111111111111111"
        let precedingEpisode = "22222222222222222222222222222222"
        let video = "33333333333333333333333333333333"
        let audio = "55555555555555555555555555555555"
        let entries = [queue.first] + queue.upcoming
        XCTAssertEqual(entries.map(\.id), [precedingMovie, precedingEpisode, video, audio])
        XCTAssertEqual(entries.first { $0.id == precedingEpisode }?.userData?.positionTicks, 80_000_000)

        let card = try XCTUnwrap(rail.first { $0.id == video })
        let focused = try await catalog.containerPlayback(for: collection, resume: true, loadedChildren: rail,
                                                          startingAtCollectionMember: card)
        let selected = try XCTUnwrap(focused)
        XCTAssertEqual(selected.first.id, video)
        XCTAssertEqual(selected.resumeTicks, 110_000_000)
        XCTAssertEqual(selected.upcoming.map(\.id), [audio])

        let archive = try XCTUnwrap(lists.first { $0.id == "archive-collection" })
        let archiveMembers = try await catalog.children(of: archive)
        let outside = try XCTUnwrap(archiveMembers.first)
        let rejected = try await catalog.containerPlayback(for: collection, resume: true, loadedChildren: rail,
                                                           startingAtCollectionMember: outside)
        XCTAssertNil(rejected)
    }

    @MainActor
    private func signInToTVPlaylistFixture() async throws -> ServerSession {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_TV_JELLYFIN_PLAYLIST_FIXTURE"],
              let address = URL(string: value), address.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin playlist fixture.")
        }
        let defaults = UserDefaults.standard
        let accounts = Accounts(demo: false, defaults: defaults)
        let viewer = try await MediaServer.signIn(baseURL: address.appending(path: "scope"), kind: .jellyfin,
                                                  username: "fixture-viewer", password: "", deviceID: accounts.deviceID)
        XCTAssertEqual(viewer.userID, "fixture")
        return viewer
    }

    @MainActor
    func testSeedAppleTVJellyfinSeriesDetailsAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_JELLYFIN_TV_SERIES_DETAILS_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin Series Details fixture.")
        }
        try seedAccount(address, name: "Jellyfin Series Details Fixture \(port)")
    }

    @MainActor
    func testSeedAppleTVJellyfinNextUpAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_NEXT_UP_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_NEXT_UP_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin Next Up fixture.")
        }
        let viewer = try seedAccount(address, name: "Jellyfin Next Up Fixture \(port)")
        if let mode = environment["MOONFIN_JELLYFIN_TV_NEXT_UP_AUDIO_MODE"]
            ?? environment["MOONFIN_JELLYFIN_TV_MANUAL_EPISODE_AUDIO_MODE"] {
            let scope = try XCTUnwrap(JellyfinSeriesAudioChoices.Scope(session: viewer, seriesID: "gallery-first"))
            let tracks = try JSONDecoder().decode(PlaybackInformation.MediaStreams.self, from: Data("""
            [{"Type":"Audio","Index":1,"Language":"eng","Title":"English","Codec":"aac"},
             {"Type":"Audio","Index":2,"Language":"jpn","Title":"Japanese","Codec":"aac"}]
            """.utf8)).tracks
            let language = mode == "live" ? "eng" : "jpn"
            let identity = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: language, title: nil))
            var choices = JellyfinSeriesAudioChoices(data: Data())
            XCTAssertTrue(choices.remember(identity, for: scope, in: tracks))
            UserDefaults.standard.set(choices.data, forKey: JellyfinSeriesAudioChoices.storageKey)
        } else if let mode = environment["MOONFIN_JELLYFIN_TV_NEXT_UP_PRIMARY_CAPTIONS_MODE"] {
            let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: viewer, seriesID: "gallery-first"))
            let tracks = try primarySeriesTestTracks([(23, "eng", "English Dialogue", false),
                                                      (71, "fra", "French Dialogue", false)])
            var choices = JellyfinSeriesPrimarySubtitleChoices(data: Data())
            XCTAssertTrue(choices.remember(.track(mode == "saved" ? 23 : 71), for: scope, in: tracks))
            UserDefaults.standard.set(choices.data, forKey: JellyfinSeriesPrimarySubtitleChoices.storageKey)
        } else if let mode = environment["MOONFIN_JELLYFIN_TV_MANUAL_EPISODE_CAPTIONS_MODE"] {
            let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: viewer, seriesID: "gallery-first"))
            let tracks = try primarySeriesTestTracks([(23, "eng", "English Dialogue", false)])
            var choices = JellyfinSeriesPrimarySubtitleChoices(data: Data())
            XCTAssertTrue(choices.remember(mode == "off" ? .off : .track(23), for: scope, in: tracks))
            UserDefaults.standard.set(choices.data, forKey: JellyfinSeriesPrimarySubtitleChoices.storageKey)
        }
    }

    @MainActor
    func testSeedAppleTVJellyfinStillWatchingAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_STILL_WATCHING_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_STILL_WATCHING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin Still Watching fixture.")
        }
        try seedAccount(address, name: "Jellyfin Still Watching Fixture \(port)")
    }

    @MainActor
    func testSeedAppleTVJellyfinTimelineAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_TIMELINE_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_TIMELINE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin Timeline fixture.")
        }
        try seedAccount(address, name: "Jellyfin Timeline Fixture \(port)")
    }

    @MainActor
    func testSeedAppleTVJellyfinCaptionsAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_CAPTIONS_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_CAPTIONS_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin captions fixture.")
        }
        try seedAccount(address, name: "Jellyfin Captions Fixture \(port)")
    }

    @MainActor
    func testSeedAppleTVJellyfinCaptionPreferencesAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_CAPTION_PREFERENCES_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_CAPTION_PREFERENCES_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin caption preferences fixture.")
        }
        try seedAccount(address, name: "Jellyfin Caption Preferences Fixture \(port)")
    }

    @MainActor
    func testSeedAppleTVJellyfinClickpadIntervalAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_CLICKPAD_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_CLICKPAD_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin clickpad fixture.")
        }
        try seedAccount(address, name: "Jellyfin Clickpad Fixture \(port)")
    }

    @MainActor
    func testSeedAppleTVJellyfinCaptionRestoreAccounts() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_JELLYFIN_TV_CAPTION_RESTORE_SEED"] == "1",
              let address = environment["MOONFIN_JELLYFIN_TV_CAPTION_RESTORE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin caption restore fixture.")
        }
        let name = "Jellyfin Caption Restore Fixture \(port)"
        try seedAccount(address, name: name, userID: "other-viewer", userName: "Other Viewer", token: "scope-other-viewer-token")
        try seedAccount(address, name: name)
    }

    @MainActor
    func testSeedAppleTVJellyfinLiveRewindAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_STOCK_LIVE_REWIND_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", address.port != nil,
              let userID = environment["MOONFIN_STOCK_LIVE_REWIND_USER"],
              let token = environment["MOONFIN_STOCK_LIVE_REWIND_TOKEN"] else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin playback fixture.")
        }
        try seedAccount(ServerSession(baseURL: address, serverName: "Jellyfin Live Rewind Fixture", kind: .jellyfin,
                                      userID: userID, userName: "dvr-viewer", token: token,
                                      deviceID: "moonfin-stock-rewind-tv"))
    }

    @MainActor
    func testSeedAppleTVJellyfinSyncPlayGuest() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SYNCPLAY_LEAVE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", address.port != nil,
              let userID = environment["MOONFIN_SYNCPLAY_LEAVE_USER"],
              let token = environment["MOONFIN_SYNCPLAY_LEAVE_TOKEN"] else {
            throw XCTSkip("Seed only the disposable Apple TV stock SyncPlay guest.")
        }
        try seedAccount(ServerSession(baseURL: address, serverName: "Jellyfin SyncPlay Fixture", kind: .jellyfin,
                                      userID: userID, userName: "sync-guest", token: token,
                                      deviceID: "moonfin-syncplay-sync-guest"))
    }

    @MainActor
    func testSeedAppleTVJellyfinActiveRecordingAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_ACTIVE_DVR_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", address.port != nil,
              let userID = environment["MOONFIN_ACTIVE_DVR_USER_ID"],
              let token = environment["MOONFIN_ACTIVE_DVR_TOKEN"] else {
            throw XCTSkip("Seed only the disposable Apple TV Jellyfin recording fixture.")
        }
        let server = ServerSession(baseURL: address, serverName: "Jellyfin DVR Fixture", kind: .jellyfin,
                                   userID: userID, userName: "dvr-viewer", token: token, deviceID: "active-dvr-tv")
        try seedAccount(server)
    }

    @MainActor
    @discardableResult
    private func seedAccount(_ address: URL, name: String, userID: String = "fixture", userName: String = "Viewer",
                             token: String = "scope-fixture-token") throws -> ServerSession {
        let server = ServerSession(baseURL: address.appending(path: "scope"), serverName: name,
                                   kind: .jellyfin, userID: userID, userName: userName, token: token,
                                   deviceID: "fixture-next-up-tv")
        try seedAccount(server)
        return server
    }

    @MainActor
    private func seedAccount(_ server: ServerSession) throws {
        let defaults = UserDefaults.standard
        defaults.set("useThisProfile", forKey: "startupAccountBehavior")
        defaults.set(server.accountID, forKey: "preferredStartupAccount")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "finishedWelcome")
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(server)
        XCTAssertEqual(accounts.active, server)
    }
}
#endif
