import Foundation
import XCTest
@testable import MoonfinNative

final class PlaybackQueueTests: XCTestCase {
    func testMusicSleepTimerUsesExactWallClockDeadlinesForAllDurationChoices() throws {
        let initial = ContinuousClock.now
        let presentation = UUID()
        let previous = UUID()
        let successor = UUID()
        for (option, seconds): (MusicSleepTimer.Option, Int) in [(.minutes15, 900), (.minutes30, 1_800), (.minutes60, 3_600)] {
            var timer = MusicSleepTimer()
            timer.select(option, presentationID: presentation, playbackID: previous, now: initial)
            let arm = try XCTUnwrap(timer.arm)
            let deadline = initial + .seconds(seconds)
            XCTAssertEqual(arm.deadline, deadline)
            timer.playbackChanged(to: successor)
            XCTAssertEqual(timer.arm, arm, "An elapsed-time timer follows this album's ordinary track changes.")
            XCTAssertFalse(timer.didFinish(successor, presentationID: presentation, now: deadline - .milliseconds(1)))
            XCTAssertFalse(timer.expire(arm, presentationID: presentation, now: deadline - .milliseconds(1)))
            XCTAssertFalse(timer.expire(arm, presentationID: UUID(), now: deadline))
            XCTAssertTrue(timer.expire(arm, presentationID: presentation, now: deadline))
            XCTAssertNil(timer.arm)
            XCTAssertFalse(timer.expire(arm, presentationID: presentation, now: deadline))
        }
    }

    func testMusicSleepTimerCancelsAndBindsTrackEndToOneOccurrence() throws {
        let initial = ContinuousClock.now
        let presentation = UUID()
        let original = UUID()
        let successor = UUID()
        var timer = MusicSleepTimer()
        timer.select(.minutes15, presentationID: presentation, playbackID: original, now: initial)
        let stale = try XCTUnwrap(timer.arm)
        timer.select(.minutes15, presentationID: presentation, playbackID: original, now: initial)
        let replaced = try XCTUnwrap(timer.arm)
        XCTAssertNotEqual(stale, replaced)
        XCTAssertFalse(timer.expire(stale, presentationID: presentation, now: initial + .seconds(900)))
        timer.select(.off, presentationID: presentation, playbackID: original, now: initial)
        XCTAssertNil(timer.arm)
        XCTAssertFalse(timer.expire(replaced, presentationID: presentation, now: initial + .seconds(900)))

        timer.select(.endOfTrack, presentationID: presentation, playbackID: original, now: initial)
        XCTAssertNil(timer.arm?.deadline)
        XCTAssertFalse(timer.didFinish(successor, presentationID: presentation, now: initial))
        XCTAssertFalse(timer.didFinish(original, presentationID: UUID(), now: initial))
        XCTAssertTrue(timer.didFinish(original, presentationID: presentation, now: initial))
        XCTAssertNil(timer.arm)

        timer.select(.endOfTrack, presentationID: presentation, playbackID: original, now: initial)
        timer.playbackChanged(to: successor)
        XCTAssertNil(timer.arm)
        XCTAssertFalse(timer.didFinish(successor, presentationID: presentation, now: initial + .seconds(600)))
    }

    // test/util/season_queue_context_test.dart
    func testSeasonQueuesSortRegularEpisodesAndKeepInlinedSpecialsInAirOrder() throws {
        let first = episode("s1e1", number: 1)
        let second = episode("s1e2", number: 2)
        let third = episode("s1e3", number: 3)
        let special = episode("airs-after", season: 0, number: 1)
        XCTAssertEqual(
            EpisodeQueuePlanner.successors(after: first, in: [third, first, second])?.map(\.id),
            [second.id, third.id]
        )
        XCTAssertEqual(
            EpisodeQueuePlanner.successors(after: first, in: [first, special, second])?.map(\.id),
            [special.id, second.id]
        )
        XCTAssertEqual(
            EpisodeQueuePlanner.successors(after: second, in: [first, second, special])?.map(\.id),
            [special.id]
        )
        XCTAssertNil(EpisodeQueuePlanner.successors(after: special, in: [first, second]))
    }

    // test/playback/silo_next_episode_test.dart
    func testSeasonFinaleContinuesWithLowestHigherRegularSeason() {
        let specials = MediaItem(id: "specials", name: "Specials", type: "Season", indexNumber: 0)
        let later = MediaItem(id: "season-4", name: "Season 4", type: "Season", indexNumber: 4)
        let next = MediaItem(id: "season-2", name: "Season 2", type: "Season", indexNumber: 2)
        let current = MediaItem(id: "season-1", name: "Season 1", type: "Season", indexNumber: 1)
        XCTAssertEqual(
            EpisodeQueuePlanner.nextSeason(after: 1, in: [later, specials, current, next])?.id,
            next.id
        )
        XCTAssertNil(EpisodeQueuePlanner.nextSeason(after: 4, in: [later, specials, current, next]))
    }

    // test/playback/silo_next_episode_test.dart and lib/util/episode_playability.dart
    func testMissingFutureAndRuntimeLessEpisodesDoNotAutoplay() throws {
        let first = episode("current", number: 1)
        let future = try decodedEpisode("future", number: 2, extra: ", \"PremiereDate\": \"2026-01-02T00:00:00.0000000Z\"")
        let nearPremiere = try decodedEpisode("near", number: 3, extra: ", \"PremiereDate\": \"2026-01-01T00:04:00Z\"")
        let virtual = try decodedEpisode("virtual", number: 4, extra: ", \"LocationType\": \"Virtual\"")
        let missing = try decodedEpisode("missing", number: 5, extra: ", \"IsMissing\": true")
        let zeroRuntime = try decodedEpisode("empty", number: 6, extra: ", \"RunTimeTicks\": 0")
        let noSources = try decodedEpisode("no-sources", number: 7, extra: ", \"MediaSources\": []")
        let wrongSeries = MediaItem(id: "other", name: "Other series", type: "Episode",
                                    indexNumber: 8, parentIndexNumber: 1, seriesID: "other-series")
        let playable = episode("available", number: 9)
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-01T00:00:00Z"))
        XCTAssertEqual(
            EpisodeQueuePlanner.successors(
                after: first,
                in: [first, future, nearPremiere, virtual, missing, zeroRuntime, noSources, wrongSeries, playable],
                now: now
            )?.map(\.id),
            [nearPremiere.id, playable.id]
        )
    }

    // test/playback/appletv_prompt_controller_test.dart
    func testCompletingAnEpisodeOffersNextAndDoesNotWrap() throws {
        var queue = PlaybackQueue(request: request("one", resumeTicks: 70_000_000))
        queue.append([request("two", resumeTicks: 30_000_000)])
        XCTAssertNil(queue.nextUp)
        XCTAssertEqual(queue.current.resumeTicks, 70_000_000)

        XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
        let next = try XCTUnwrap(queue.nextUp)
        XCTAssertEqual(next.itemID, "two")
        XCTAssertTrue(queue.advance(next))
        XCTAssertEqual(queue.current.itemID, "two")
        XCTAssertEqual(queue.current.resumeTicks, 0)

        XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
        XCTAssertNil(queue.nextUp)
    }

    // The Flutter controller checks integral source-clock boundaries at 1000ms and 500ms.
    func testNextUpDisplayUsesTheExactSourceWindowForEachMode() {
        let timeline = PlaybackTimeline(policy: nil, offset: 10, duration: 120)
        XCTAssertEqual(timeline.nextUpWindow(at: 118.999), .outside)
        XCTAssertEqual(timeline.nextUpWindow(at: 119), .extended)
        XCTAssertEqual(timeline.nextUpWindow(at: 119.499), .extended)
        XCTAssertEqual(timeline.nextUpWindow(at: 119.5), .minimal)
        XCTAssertEqual(timeline.nextUpWindow(at: 120), .outside)
        XCTAssertEqual(timeline.nextUpWindow(at: .nan), .outside)
        XCTAssertEqual(PlaybackTimeline(policy: nil).nextUpWindow(at: 119.5), .outside)
        XCTAssertTrue(PlaybackNextUpDisplay.extended.includes(.extended))
        XCTAssertTrue(PlaybackNextUpDisplay.extended.includes(.minimal))
        XCTAssertFalse(PlaybackNextUpDisplay.minimal.includes(.extended))
        XCTAssertTrue(PlaybackNextUpDisplay.minimal.includes(.minimal))
        XCTAssertFalse(PlaybackNextUpDisplay.disabled.includes(.minimal))
    }

    func testNextUpWindowUsesATerminalCutWithoutChangingEDLCompletion() throws {
        let edits = try EdlPlaybackPolicy.parse("80 90 0\n117 120 0\n119 120 1")
        let timeline = PlaybackTimeline(policy: edits, duration: 120)
        XCTAssertEqual(timeline.nextUpWindow(at: 89), .outside)
        XCTAssertEqual(timeline.nextUpWindow(at: 115.999), .outside)
        XCTAssertEqual(timeline.nextUpWindow(at: 116), .extended)
        XCTAssertEqual(timeline.nextUpWindow(at: 116.5), .minimal)
        XCTAssertEqual(timeline.nextUpWindow(at: 117), .outside)
        XCTAssertTrue(timeline.resolve(mediaTime: 117).isFinished)
        XCTAssertEqual(timeline.resolve(mediaTime: 117).mediaTime, 120)
    }

    func testPreviewCandidateSharesTheFinishedOfferAndRejectsARepeatedCurrentTitle() throws {
        var queue = PlaybackQueue(request: request("one"))
        queue.append([request("one"), request("two")], allowRepeats: true)
        XCTAssertNil(queue.nextUpPreview)
        queue.removeUpcoming(at: [0])
        let preview = try XCTUnwrap(queue.nextUpPreview)
        XCTAssertNil(queue.nextUp)
        XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
        XCTAssertEqual(queue.nextUp, preview)
        queue.dismissNextUp()
        XCTAssertNil(queue.nextUpPreview)
    }

    // The Flutter prompt owns one timer from appearance until completion or removal.
    func testVisiblePreviewAndFinishedOfferShareTheSameCountdownIdentity() throws {
        #if os(iOS)
        var queue = PlaybackQueue(request: serverRequest("one", kind: .jellyfin))
        queue.append([serverRequest("two", kind: .jellyfin)])
        let offer = try XCTUnwrap(queue.nextUpPreview)
        let preview = try XCTUnwrap(queue.timedNextUp(preview: offer, timeout: .sevenSeconds, autoplay: true))
        XCTAssertNil(queue.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true))
        XCTAssertNil(queue.timedNextUp(preview: offer, timeout: .off, autoplay: true))
        XCTAssertEqual(queue.timedNextUp(preview: offer, timeout: .sevenSeconds, autoplay: true), preview)

        XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
        XCTAssertEqual(queue.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true), preview)
        XCTAssertNotEqual(queue.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: false), preview)
        queue.dismissNextUp()
        XCTAssertNil(queue.timedNextUp(preview: offer, timeout: .sevenSeconds, autoplay: true))
        #endif
    }

    func testEarlyNextUpCountdownIsScopedToSameProfileOnlineJellyfinAndEmbyVideo() throws {
        #if os(iOS)
        for kind in [ServerKind.jellyfin, .emby] {
            var queue = PlaybackQueue(request: serverRequest("one", kind: kind))
            queue.append([serverRequest("two", kind: kind)])
            let preview = try XCTUnwrap(queue.nextUpPreview)
            XCTAssertNotNil(queue.timedNextUp(preview: preview, timeout: .sevenSeconds, autoplay: false))
        }
        var offline = serverRequest("two", kind: .jellyfin)
        offline.localURL = URL(fileURLWithPath: "/offline.mp4")
        let excluded = [serverRequest("two", kind: .plex), serverRequest("two", kind: .emby),
                        serverRequest("two", kind: .jellyfin, user: "other"),
                        serverRequest("two", kind: .jellyfin, account: "other"),
                        serverRequest("two", kind: .jellyfin, host: "other.test"), offline, request("two")]
        for next in excluded {
            var queue = PlaybackQueue(request: serverRequest("one", kind: .jellyfin))
            queue.append([next])
            let preview = try XCTUnwrap(queue.nextUpPreview)
            XCTAssertNil(queue.timedNextUp(preview: preview, timeout: .sevenSeconds, autoplay: true))
            XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
            XCTAssertNotNil(queue.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true))
        }
        #endif
    }

    func testPlexPreviewUsesOnlyAnExactSameProfileAndSeriesDirectFile() throws {
        #if os(iOS)
        let active = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: "1", partID: 41, key: "/library/parts/41/active.mp4"))
        let candidate = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: "2", partID: 42, key: "/library/parts/42/next.mp4"))
        func episode(_ id: String, series: String = "series", token: String = "token") -> PlaybackRequest {
            var request = serverRequest(id, kind: .plex, token: token)
            request.deviceID = "player"
            request.episodeContext = PlaybackEpisodeContext(item: MediaItem(id: id, name: id, type: "Episode", seriesID: series))
            return request
        }
        let first = episode("one")
        var next = episode("two")
        next.plexDirectEpisodeFile = candidate
        var queue = PlaybackQueue(request: first)
        queue.append([next])
        let offer = try XCTUnwrap(queue.nextUpPreview)
        XCTAssertNil(queue.timedNextUp(preview: offer, timeout: .sevenSeconds, autoplay: true))
        let preview = try XCTUnwrap(queue.timedNextUp(preview: offer, timeout: .sevenSeconds, autoplay: true,
                                                   verifiedPlexFile: active))
        XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
        XCTAssertEqual(queue.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true, verifiedPlexFile: active), preview)
        XCTAssertTrue(queue.advance(offer, requiring: candidate))
        XCTAssertEqual(queue.current.requiredPlexNextUpFile, candidate)
        queue.restartCurrent()
        XCTAssertNil(queue.current.requiredPlexNextUpFile)

        var noFile = next
        noFile.plexDirectEpisodeFile = nil
        var capped = next
        capped.maxStreamingBitrate = 8_000_000
        var cappedOriginal = first
        cappedOriginal.maxStreamingBitrate = 8_000_000
        var cappedQueue = PlaybackQueue(request: cappedOriginal)
        cappedQueue.append([capped])
        XCTAssertEqual(cappedQueue.matchingPlexNextUpFile(verifiedPlexFile: active), candidate)
        let audio = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: "Japanese"))
        let cappedOffer = try XCTUnwrap(cappedQueue.nextUpPreview)
        XCTAssertTrue(cappedQueue.finish(playbackID: cappedQueue.playbackID))
        var dismissed = cappedQueue
        dismissed.dismissNextUp()
        let named = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: "Japanese"))
        var cappedNamedQueue = cappedQueue
        let namedTracks = PlaybackEpisodeTrackSelection(audio: audio, subtitle: .track(named))
        XCTAssertFalse(dismissed.advance(cappedOffer, requiring: candidate, carryingPlexTracks: namedTracks))
        XCTAssertNil(dismissed.current.requiredPlexNextUpSidecar)
        XCTAssertTrue(cappedNamedQueue.advance(cappedOffer, requiring: candidate, carryingPlexTracks: namedTracks))
        XCTAssertEqual(cappedNamedQueue.current.requiredPlexNextUpSidecar, named)
        XCTAssertFalse(cappedNamedQueue.current.requiredPlexNextUpSubtitleOff)
        XCTAssertEqual(cappedNamedQueue.current.requiredPlexNextUpAudio, audio)
        cappedNamedQueue.restartCurrent()
        XCTAssertNil(cappedNamedQueue.current.requiredPlexNextUpSidecar)

        let embedded = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "fr", title: "French"))
        var cappedEmbeddedQueue = cappedQueue
        let embeddedTracks = PlaybackEpisodeTrackSelection(audio: audio, subtitle: .plexEmbedded(embedded))
        XCTAssertFalse(dismissed.advance(cappedOffer, requiring: candidate, carryingPlexTracks: embeddedTracks))
        XCTAssertNil(dismissed.current.requiredPlexNextUpEmbedded)
        XCTAssertTrue(cappedEmbeddedQueue.advance(cappedOffer, requiring: candidate, carryingPlexTracks: embeddedTracks))
        XCTAssertEqual(cappedEmbeddedQueue.current.requiredPlexNextUpEmbedded, embedded)
        XCTAssertEqual(cappedEmbeddedQueue.current.requiredPlexNextUpAudio, audio)
        XCTAssertFalse(cappedEmbeddedQueue.current.requiredPlexNextUpSubtitleOff)
        XCTAssertNil(cappedEmbeddedQueue.current.requiredPlexNextUpSidecar)
        cappedEmbeddedQueue.restartCurrent()
        XCTAssertNil(cappedEmbeddedQueue.current.requiredPlexNextUpEmbedded)
        let tracks = PlaybackEpisodeTrackSelection(audio: audio, subtitle: .off)
        XCTAssertFalse(dismissed.advance(cappedOffer, requiring: candidate, carryingPlexTracks: tracks))
        XCTAssertNil(dismissed.current.requiredPlexNextUpAudio)
        XCTAssertFalse(dismissed.current.requiredPlexNextUpSubtitleOff)
        XCTAssertTrue(cappedQueue.advance(cappedOffer, requiring: candidate, carryingPlexTracks: tracks))
        XCTAssertEqual(cappedQueue.current.requiredPlexNextUpAudio, audio)
        XCTAssertTrue(cappedQueue.current.requiredPlexNextUpSubtitleOff)
        XCTAssertEqual(cappedQueue.current.requiredPlexNextUpFile, candidate)
        cappedQueue.restartCurrent()
        XCTAssertNil(cappedQueue.current.requiredPlexNextUpAudio)
        XCTAssertFalse(cappedQueue.current.requiredPlexNextUpSubtitleOff)
        var changedCap = capped
        changedCap.maxStreamingBitrate = 4_000_000
        var changedCapQueue = PlaybackQueue(request: cappedOriginal)
        changedCapQueue.append([changedCap])
        XCTAssertNil(changedCapQueue.matchingPlexNextUpFile(verifiedPlexFile: active))

        var differentProfile = episode("two", token: "other-profile")
        differentProfile.plexDirectEpisodeFile = candidate
        var differentDevice = next
        differentDevice.deviceID = "another-device"
        var differentSeries = episode("two", series: "another-series")
        differentSeries.plexDirectEpisodeFile = candidate
        for excluded in [noFile, capped, differentProfile, differentDevice, differentSeries] {
            var unsupported = PlaybackQueue(request: first)
            unsupported.append([excluded])
            let offer = try XCTUnwrap(unsupported.nextUpPreview)
            XCTAssertNil(unsupported.timedNextUp(preview: offer, timeout: .sevenSeconds, autoplay: true,
                                                 verifiedPlexFile: active))
            XCTAssertTrue(unsupported.finish(playbackID: unsupported.playbackID))
            XCTAssertNotNil(unsupported.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true))
        }
        #endif
    }

    func testOnlyAConfirmedFinalDirectOriginalCanPreserveTheSplitNextUpDeadline() throws {
        #if os(iOS)
        func episode(_ id: String, version: String, files: [Int]) throws -> PlaybackRequest {
            var request = serverRequest(id, kind: .plex)
            request.deviceID = "split-direct-player"
            request.episodeContext = PlaybackEpisodeContext(item: MediaItem(id: id, name: id, type: "Episode", seriesID: "series"))
            request.mediaSourceID = version
            request.plexSplitEpisode = PlexSplitEpisode(sourceID: version, files: try files.map { id in
                try XCTUnwrap(PlexPreplayFile(partID: id, key: "/library/parts/\(id)/original.mp4"))
            })
            return request
        }
        let first = try episode("old", version: "25", files: [41, 42])
        var next = try episode("new", version: "26", files: [43, 44])
        next.resumeTicks = 650_000_000
        let original = try XCTUnwrap(first.plexSplitEpisode)
        let successor = try XCTUnwrap(next.plexSplitEpisode)
        let session = UUID()
        let media = PlexCatalog.Playable(sourceID: original.sourceID, parts: original.files.enumerated().map { part in
            PlexCatalog.Playable.Part(key: part.element.key, offset: Double(part.offset) * 32, id: part.element.partID)
        }, runtime: 125, mediaIndex: 0)
        let url = try XCTUnwrap(URL(string: "https://media.test/library/parts/42/original.mp4"))
        var stream = PlaybackServer.Stream(url: url, sourceID: original.sourceID, sessionID: session.uuidString,
                                           liveStreamID: nil, runtime: 125, method: "DirectPlay", plexMedia: media, partIndex: 0,
                                           verifiedDirectSplitEpisode: original)
        XCTAssertNil(stream.verifiedFinalSplitChild)
        stream.partIndex = 1
        let final = try XCTUnwrap(stream.verifiedFinalSplitChild)
        XCTAssertEqual(final.session, .direct(session))
        var wrongFile = stream
        wrongFile.plexMedia?.parts[1].id = 99
        XCTAssertNil(wrongFile.verifiedFinalSplitChild)
        var encoderBacked = stream
        encoderBacked.encoderSessionID = UUID().uuidString
        XCTAssertNil(encoderBacked.verifiedFinalSplitChild)
        var noGraph = stream
        noGraph.verifiedDirectSplitEpisode = nil
        XCTAssertNil(noGraph.verifiedFinalSplitChild)

        var queue = PlaybackQueue(request: first)
        queue.append([next])
        let offer = try XCTUnwrap(queue.nextUpPreview)
        XCTAssertNil(queue.timedNextUp(preview: offer, timeout: .sevenSeconds, autoplay: true))
        let timed = try XCTUnwrap(queue.timedNextUp(preview: offer, timeout: .sevenSeconds, autoplay: true,
                                                   verifiedPlexSplitChild: final))
        let capped = PlexSplitNextUpChild(rendition: original, session: .capped(UUID()))
        XCTAssertNil(queue.timedNextUp(preview: offer, timeout: .sevenSeconds, autoplay: true, verifiedPlexSplitChild: capped))
        XCTAssertNil(queue.timedNextUp(preview: offer, timeout: .off, autoplay: true, verifiedPlexSplitChild: final))

        var explicitTarget = next
        var draft = PlaybackTrackSelection()
        draft.audioIndex = 7
        explicitTarget.trackSelection = draft
        var explicitQueue = PlaybackQueue(request: first)
        explicitQueue.append([explicitTarget])
        XCTAssertNil(explicitQueue.splitNextUpTarget)
        XCTAssertFalse(explicitQueue.startsNextUpCountdownInPreview(verifiedPlexSplitChild: final))
        var explicitOld = first
        explicitOld.trackSelection = draft
        var explicitOldQueue = PlaybackQueue(request: explicitOld)
        explicitOldQueue.append([next])
        XCTAssertFalse(explicitOldQueue.requiresSplitNextUpProof, "Explicit split-file playback keeps its existing track selection.")

        XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
        XCTAssertNil(queue.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true))
        XCTAssertEqual(queue.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true,
                                        verifiedPlexSplitChild: final), timed)
        XCTAssertTrue(queue.advance(offer, requiringPlexSplit: successor))
        XCTAssertEqual(queue.current.resumeTicks, 0)
        XCTAssertEqual(queue.current.requiredPlexDirectSplitEpisode, successor)
        XCTAssertNil(queue.current.requiredPlexCappedSplitEpisode)
        XCTAssertNil(queue.current.trackSelection)
        queue.restartCurrent()
        XCTAssertNil(queue.current.requiredPlexDirectSplitEpisode)
        #endif
    }

    func testMixedDirectNextUpRequiresTheExactOldOriginalAndPinsTheFreshShape() throws {
        #if os(iOS)
        func episode(_ id: String, source: String) -> PlaybackRequest {
            var request = serverRequest(id, kind: .plex)
            request.deviceID = "mixed-player"
            request.episodeContext = PlaybackEpisodeContext(item: MediaItem(id: id, name: id, type: "Episode", seriesID: "series"))
            request.mediaSourceID = source
            request.resumeTicks = 650_000_000
            return request
        }
        let file = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: "25", partID: 41, key: "/library/parts/41/original.mp4"))
        let parts = try [42, 43].map { (id: Int) in
            try XCTUnwrap(PlexPreplayFile(partID: id, key: "/library/parts/\(id)/original.mp4"))
        }
        let split = try XCTUnwrap(PlexSplitEpisode(sourceID: "26", files: parts))
        var single = episode("single", source: file.sourceID)
        single.plexDirectEpisodeFile = file
        var multiple = episode("split", source: split.sourceID)
        multiple.plexSplitEpisode = split
        let directChild = PlexSplitNextUpChild(rendition: split, session: .direct(UUID()))
        let cappedChild = PlexSplitNextUpChild(rendition: split, session: .capped(UUID()))
        let unrelatedFile = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: "25", partID: 62, key: "/library/parts/62/original.mp4"))
        let choices = PlaybackEpisodeTrackSelection(subtitle: .off)

        var oneToMany = PlaybackQueue(request: single)
        oneToMany.append([multiple])
        let splitOffer = try XCTUnwrap(oneToMany.nextUpPreview)
        XCTAssertEqual(oneToMany.mixedPlexNextUpTarget, .split(split))
        XCTAssertNil(oneToMany.timedNextUp(preview: splitOffer, timeout: .sevenSeconds, autoplay: true))
        XCTAssertNil(oneToMany.timedNextUp(preview: splitOffer, timeout: .sevenSeconds, autoplay: true, verifiedPlexFile: unrelatedFile))
        let singlePreview = try XCTUnwrap(oneToMany.timedNextUp(preview: splitOffer, timeout: .sevenSeconds, autoplay: true,
                                                               verifiedPlexFile: file))
        XCTAssertTrue(oneToMany.finish(playbackID: oneToMany.playbackID))
        XCTAssertNil(oneToMany.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true))
        XCTAssertEqual(oneToMany.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true, verifiedPlexFile: file), singlePreview)
        XCTAssertFalse(oneToMany.advance(splitOffer, requiringMixedPlexTarget: .file(file)))
        XCTAssertFalse(oneToMany.advance(splitOffer, carryingPlexTracks: choices))
        XCTAssertTrue(oneToMany.advance(splitOffer, requiringMixedPlexTarget: .split(split)))
        XCTAssertEqual(oneToMany.current.resumeTicks, 0)
        XCTAssertEqual(oneToMany.current.requiredPlexDirectSplitEpisode, split)
        XCTAssertNil(oneToMany.current.requiredPlexNextUpFile)
        XCTAssertNil(oneToMany.plexNextUpTracks)

        var manyToOne = PlaybackQueue(request: multiple)
        manyToOne.append([single])
        let singleOffer = try XCTUnwrap(manyToOne.nextUpPreview)
        XCTAssertEqual(manyToOne.mixedPlexNextUpTarget, .file(file))
        XCTAssertNil(manyToOne.timedNextUp(preview: singleOffer, timeout: .sevenSeconds, autoplay: true,
                                           verifiedPlexSplitChild: cappedChild))
        XCTAssertNil(manyToOne.timedNextUp(preview: singleOffer, timeout: .off, autoplay: true, verifiedPlexSplitChild: directChild))
        let splitPreview = try XCTUnwrap(manyToOne.timedNextUp(preview: singleOffer, timeout: .sevenSeconds, autoplay: true,
                                                              verifiedPlexSplitChild: directChild))
        XCTAssertTrue(manyToOne.finish(playbackID: manyToOne.playbackID))
        XCTAssertNil(manyToOne.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true))
        XCTAssertEqual(manyToOne.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true,
                                            verifiedPlexSplitChild: directChild), splitPreview)
        XCTAssertTrue(manyToOne.advance(singleOffer, requiringMixedPlexTarget: .file(file)))
        XCTAssertEqual(manyToOne.current.resumeTicks, 0)
        XCTAssertEqual(manyToOne.current.requiredPlexNextUpFile, file)
        XCTAssertNil(manyToOne.current.requiredPlexDirectSplitEpisode)
        XCTAssertNil(manyToOne.plexNextUpTracks)
        manyToOne.restartCurrent()
        XCTAssertNil(manyToOne.current.requiredPlexNextUpFile)

        var wrongAccount = multiple
        wrongAccount.accountID = "another-profile"
        var wrongVersion = multiple
        wrongVersion.mediaSourceID = "41"
        var explicitlySelected = multiple
        var draft = PlaybackTrackSelection()
        draft.audioIndex = 19
        explicitlySelected.trackSelection = draft
        var unavailableGraph = multiple
        unavailableGraph.plexSplitEpisode = nil
        for different in [wrongAccount, wrongVersion, explicitlySelected, unavailableGraph] {
            var queue = PlaybackQueue(request: single)
            queue.append([different])
            XCTAssertNil(queue.mixedPlexNextUpTarget)
            XCTAssertFalse(queue.startsNextUpCountdownInPreview(verifiedPlexFile: file))
        }
        single.maxStreamingBitrate = 4_000_000
        var mismatchedCap = PlaybackQueue(request: single)
        mismatchedCap.append([multiple])
        XCTAssertNil(mismatchedCap.mixedPlexNextUpTarget)
        XCTAssertFalse(mismatchedCap.startsNextUpCountdownInPreview(verifiedPlexFile: file))
        #endif
    }


    func testMixedCappedPlexNextUpPinsTheExactShapesWithNoCarriedTrackPreferences() throws {
        #if os(iOS)
        func episode(_ id: String, source: String) -> PlaybackRequest {
            var request = serverRequest(id, kind: .plex)
            request.deviceID = "mixed-capped-player"
            request.episodeContext = PlaybackEpisodeContext(item: MediaItem(id: id, name: id, type: "Episode", seriesID: "series"))
            request.mediaSourceID = source
            request.maxStreamingBitrate = 4_000_000
            request.resumeTicks = 650_000_000
            return request
        }
        let single = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: "31", partID: 51, key: "/library/parts/51/movie.mp4"))
        let files = try [52, 53].map { (part: Int) in
            try XCTUnwrap(PlexPreplayFile(partID: part, key: "/library/parts/\(part)/movie.mp4"))
        }
        let split = try XCTUnwrap(PlexSplitEpisode(sourceID: "32", files: files))
        var one = episode("single", source: single.sourceID)
        one.plexDirectEpisodeFile = single
        var two = episode("split", source: split.sourceID)
        two.plexSplitEpisode = split
        let cappedChild = PlexSplitNextUpChild(rendition: split, session: .capped(UUID()))
        let directChild = PlexSplitNextUpChild(rendition: split, session: .direct(UUID()))

        var singleToSplit = PlaybackQueue(request: one)
        singleToSplit.append([two])
        let splitOffer = try XCTUnwrap(singleToSplit.nextUpPreview)
        XCTAssertEqual(singleToSplit.mixedPlexNextUpTarget, .split(split))
        XCTAssertNil(singleToSplit.timedNextUp(preview: splitOffer, timeout: .sevenSeconds, autoplay: true))
        let pendingSplit = try XCTUnwrap(singleToSplit.timedNextUp(preview: splitOffer, timeout: .sevenSeconds, autoplay: true,
                                                                  verifiedPlexFile: single))
        XCTAssertTrue(singleToSplit.finish(playbackID: singleToSplit.playbackID))
        XCTAssertNil(singleToSplit.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true))
        XCTAssertEqual(singleToSplit.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true,
                                                verifiedPlexFile: single), pendingSplit)
        XCTAssertFalse(singleToSplit.advance(splitOffer))
        XCTAssertTrue(singleToSplit.advance(splitOffer, requiringMixedPlexTarget: .split(split)))
        XCTAssertEqual(singleToSplit.current.requiredPlexCappedSplitEpisode, split)
        XCTAssertNil(singleToSplit.current.requiredPlexDirectSplitEpisode)
        XCTAssertNil(singleToSplit.current.requiredPlexNextUpFile)
        XCTAssertEqual(singleToSplit.current.resumeTicks, 0)
        XCTAssertEqual(singleToSplit.current.maxStreamingBitrate, 4_000_000)

        var splitToSingle = PlaybackQueue(request: two)
        splitToSingle.append([one])
        let singleOffer = try XCTUnwrap(splitToSingle.nextUpPreview)
        XCTAssertEqual(splitToSingle.mixedPlexNextUpTarget, .file(single))
        XCTAssertNil(splitToSingle.timedNextUp(preview: singleOffer, timeout: .sevenSeconds, autoplay: true,
                                              verifiedPlexSplitChild: directChild))
        let pendingSingle = try XCTUnwrap(splitToSingle.timedNextUp(preview: singleOffer, timeout: .sevenSeconds, autoplay: true,
                                                                  verifiedPlexSplitChild: cappedChild))
        XCTAssertTrue(splitToSingle.finish(playbackID: splitToSingle.playbackID))
        XCTAssertNil(splitToSingle.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true, verifiedPlexSplitChild: directChild))
        XCTAssertEqual(splitToSingle.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true,
                                                verifiedPlexSplitChild: cappedChild), pendingSingle)
        XCTAssertTrue(splitToSingle.advance(singleOffer, requiringMixedPlexTarget: .file(single)))
        XCTAssertEqual(splitToSingle.current.requiredPlexNextUpFile, single)
        XCTAssertNil(splitToSingle.current.requiredPlexCappedSplitEpisode)
        XCTAssertNil(splitToSingle.current.requiredPlexNextUpAudio)
        XCTAssertNil(splitToSingle.current.requiredPlexNextUpSidecar)
        XCTAssertNil(splitToSingle.current.requiredPlexNextUpEmbedded)
        XCTAssertFalse(splitToSingle.current.requiredPlexNextUpSubtitleOff)
        XCTAssertEqual(splitToSingle.current.resumeTicks, 0)

        var differentRate = two
        differentRate.maxStreamingBitrate = 6_000_000
        var differentProfile = two
        differentProfile.accountID = "another-profile"
        var differentVersion = two
        differentVersion.mediaSourceID = "33"
        var selections = PlaybackTrackSelection()
        selections.audioIndex = 12
        var explicit = two
        explicit.trackSelection = selections
        for candidate in [differentRate, differentProfile, differentVersion, explicit] {
            var queue = PlaybackQueue(request: one)
            queue.append([candidate])
            XCTAssertNil(queue.mixedPlexNextUpTarget)
            XCTAssertFalse(queue.startsNextUpCountdownInPreview(verifiedPlexFile: single))
        }
        #endif
    }

    func testOnlyAnExactFinalCappedChildCanStartOrCompleteTheSplitPreviewTimer() throws {
        #if os(iOS)
        let oldFiles = try [41, 42].map { (id: Int) in
            try XCTUnwrap(PlexPreplayFile(partID: id, key: "/library/parts/\(id)/original.mp4"))
        }
        let nextFiles = try [43, 44].map { (id: Int) in
            try XCTUnwrap(PlexPreplayFile(partID: id, key: "/library/parts/\(id)/next.mp4"))
        }
        let original = try XCTUnwrap(PlexSplitEpisode(sourceID: "25", files: oldFiles))
        let target = try XCTUnwrap(PlexSplitEpisode(sourceID: "26", files: nextFiles))
        let logicalSession = UUID()
        let active = UUID()
        let media = PlexCatalog.Playable(sourceID: original.sourceID,
                                         parts: oldFiles.enumerated().map {
            PlexCatalog.Playable.Part(key: $0.element.key, offset: Double($0.offset) * 32, id: $0.element.partID)
        }, runtime: 125, mediaIndex: 0)
        let url = try XCTUnwrap(URL(string: "https://media.test/video/:/transcode/universal/start.m3u8"))
        var stream = PlaybackServer.Stream(url: url, sourceID: original.sourceID, sessionID: logicalSession.uuidString,
                                           liveStreamID: nil, runtime: 125, method: "Transcode", plexMedia: media,
                                           partIndex: 0, encoderSessionID: active.uuidString, verifiedCappedSplitEpisode: original)
        XCTAssertNil(stream.verifiedFinalSplitChild)
        stream.partIndex = 1
        let final = try XCTUnwrap(stream.verifiedFinalSplitChild)
        XCTAssertEqual(final.rendition, original)
        XCTAssertEqual(final.session, .capped(active))
        var reusingTimeline = stream
        reusingTimeline.encoderSessionID = logicalSession.uuidString
        XCTAssertNil(reusingTimeline.verifiedFinalSplitChild)
        var changedGraph = stream
        changedGraph.plexMedia?.parts[0].id = 79
        XCTAssertNil(changedGraph.verifiedFinalSplitChild)

        func episode(_ id: String, split: PlexSplitEpisode?, series: String = "series", token: String = "token") -> PlaybackRequest {
            var request = serverRequest(id, kind: .plex, token: token)
            request.deviceID = "player"
            request.maxStreamingBitrate = 4_000_000
            request.episodeContext = PlaybackEpisodeContext(item: MediaItem(id: id, name: id, type: "Episode", seriesID: series))
            request.plexSplitEpisode = split
            request.mediaSourceID = split?.sourceID
            return request
        }
        let first = episode("old", split: original)
        var next = episode("next", split: target)
        next.resumeTicks = 650_000_000
        var queue = PlaybackQueue(request: first)
        queue.append([next])
        let offer = try XCTUnwrap(queue.nextUpPreview)
        XCTAssertEqual(queue.splitNextUpTarget, target)
        XCTAssertNil(queue.timedNextUp(preview: offer, timeout: .sevenSeconds, autoplay: true))
        XCTAssertNil(queue.timedNextUp(preview: offer, timeout: .off, autoplay: true, verifiedPlexSplitChild: final))
        let preview = try XCTUnwrap(queue.timedNextUp(preview: offer, timeout: .sevenSeconds, autoplay: true,
                                                   verifiedPlexSplitChild: final))
        var substituted = stream
        substituted.encoderSessionID = UUID().uuidString
        let replacementChild = try XCTUnwrap(substituted.verifiedFinalSplitChild)
        XCTAssertNotEqual(preview, queue.timedNextUp(preview: offer, timeout: .sevenSeconds, autoplay: true,
                                                     verifiedPlexSplitChild: replacementChild))
        XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
        XCTAssertNil(queue.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true))
        XCTAssertEqual(queue.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true, verifiedPlexSplitChild: final), preview)
        var dismissed = queue
        dismissed.dismissNextUp()
        XCTAssertFalse(dismissed.advance(offer, requiringPlexSplit: target))
        XCTAssertFalse(queue.advance(offer, requiringPlexSplit: original))
        XCTAssertTrue(queue.advance(offer, requiringPlexSplit: target))
        XCTAssertEqual(queue.current.resumeTicks, 0)
        XCTAssertEqual(queue.current.requiredPlexCappedSplitEpisode, target)
        XCTAssertNil(queue.current.requiredPlexNextUpFile)
        XCTAssertNil(queue.current.requiredPlexNextUpAudio)
        XCTAssertNil(queue.current.requiredPlexNextUpSidecar)
        XCTAssertNil(queue.current.requiredPlexNextUpEmbedded)
        XCTAssertFalse(queue.current.requiredPlexNextUpSubtitleOff)
        queue.restartCurrent()
        XCTAssertNil(queue.current.requiredPlexCappedSplitEpisode)

        var wrongCap = next
        wrongCap.maxStreamingBitrate = 8_000_000
        var wrongDevice = next
        wrongDevice.deviceID = "other"
        var wrongVersion = next
        wrongVersion.mediaSourceID = "99"
        var explicit = next
        var tracks = PlaybackTrackSelection()
        tracks.audioIndex = 74
        explicit.trackSelection = tracks
        for candidate in [wrongCap, wrongDevice, wrongVersion, explicit, episode("next", split: nil),
                          episode("next", split: target, series: "other"), episode("next", split: target, token: "other")] {
            var rejected = PlaybackQueue(request: first)
            rejected.append([candidate])
            XCTAssertNil(rejected.splitNextUpTarget)
            XCTAssertNil(rejected.timedNextUp(preview: rejected.nextUpPreview, timeout: .sevenSeconds, autoplay: true,
                                             verifiedPlexSplitChild: final))
            XCTAssertTrue(rejected.finish(playbackID: rejected.playbackID))
            XCTAssertNil(rejected.timedNextUp(preview: nil, timeout: .sevenSeconds, autoplay: true,
                                             verifiedPlexSplitChild: final))
        }
        #endif
    }

    func testNextUpTimeoutOffersTheFlutterRangeInWholeSeconds() {
        XCTAssertEqual(PlaybackNextUpTimeout.allCases.map(\.rawValue), Array(stride(from: 0, through: 30_000, by: 1_000)))
        XCTAssertEqual(PlaybackNextUpTimeout(rawValue: 7_000), .sevenSeconds)
        XCTAssertEqual(PlaybackNextUpTimeout(rawValue: 0), .off)
        XCTAssertNil(PlaybackNextUpTimeout(rawValue: -1_000))
        XCTAssertNil(PlaybackNextUpTimeout(rawValue: 3_500))
        XCTAssertNil(PlaybackNextUpTimeout(rawValue: 31_000))
    }

    func testAStaleCountdownCannotAdvanceAfterReplayOrClosingNextUp() throws {
        var queue = PlaybackQueue(request: request("one"))
        queue.append([request("two")])
        let firstPlayback = queue.playbackID
        XCTAssertTrue(queue.finish(playbackID: firstPlayback))
        let dismissed = try XCTUnwrap(queue.nextUp)
        queue.dismissNextUp()
        XCTAssertFalse(queue.advance(dismissed))
        XCTAssertFalse(queue.finish(playbackID: firstPlayback))

        queue.restartCurrent()
        XCTAssertNotEqual(queue.playbackID, firstPlayback)
        XCTAssertFalse(queue.finish(playbackID: firstPlayback))
        XCTAssertFalse(queue.advance(dismissed))
        XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
        XCTAssertEqual(queue.nextUp?.itemID, "two")
    }

    func testOfferedNextUpCannotSelectAReplacementVersionInsertedDuringQueueEdits() throws {
        var queue = PlaybackQueue(request: request("one"))
        var firstVersion = request("two")
        firstVersion.mediaSourceID = "standard"
        queue.append([firstVersion, request("three")])
        XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
        let originalOffer = try XCTUnwrap(queue.nextUp)

        queue.removeUpcoming(at: IndexSet(integer: 0))
        var replacement = request("two")
        replacement.mediaSourceID = "alternate"
        queue.append([replacement])
        queue.moveUpcoming(from: IndexSet(integer: 1), to: 0)
        let currentOffer = try XCTUnwrap(queue.nextUp)
        XCTAssertEqual(currentOffer.itemID, originalOffer.itemID)
        XCTAssertNotEqual(originalOffer, currentOffer)
        XCTAssertFalse(queue.advance(originalOffer))
        XCTAssertEqual(queue.current.itemID, "one")
        XCTAssertTrue(queue.advance(currentOffer))
        XCTAssertEqual(queue.current.mediaSourceID, "alternate")
    }

    // packages/playback_core/lib/src/queue_service.dart
    func testManualSelectionAndQueueEditsLeaveCurrentItemIntact() {
        var queue = PlaybackQueue(request: request("one"))
        queue.append([request("one"), request("two"), request("three"), request("four"), request("two")])
        XCTAssertEqual(queue.upcoming.map(\.itemID), ["two", "three", "four"])

        queue.moveUpcoming(from: IndexSet(integer: 2), to: 0)
        queue.removeUpcoming(at: IndexSet(integer: 1))
        XCTAssertEqual(queue.current.itemID, "one")
        XCTAssertEqual(queue.upcoming.map(\.itemID), ["four", "three"])

        XCTAssertTrue(queue.playUpcoming(at: 1))
        XCTAssertEqual(queue.current.itemID, "three")
        XCTAssertTrue(queue.playPrevious())
        XCTAssertEqual(queue.current.itemID, "four")
    }

    func testFinishingBeforeEpisodeLookupReturnsStillOffersTheNextEpisode() {
        var queue = PlaybackQueue(request: request("one"))
        XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
        XCTAssertNil(queue.nextUp)
        queue.append([request("two")])
        XCTAssertEqual(queue.nextUp?.itemID, "two")
    }

    private func episode(_ id: String, season: Int = 1, number: Int) -> MediaItem {
        MediaItem(id: id, name: id, type: "Episode", indexNumber: number, parentIndexNumber: season, seriesID: "series")
    }

    private func decodedEpisode(_ id: String, number: Int, extra: String) throws -> MediaItem {
        let json = """
            {"Id":"\(id)","Name":"\(id)","Type":"Episode","SeriesId":"series","ParentIndexNumber":1,"IndexNumber":\(number)\(extra)}
            """
        return try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
    }

    private func request(_ id: String, resumeTicks: Int64 = 0) -> PlaybackRequest {
        PlaybackRequest(title: id, itemID: id, serverURL: nil, userID: "", authorization: "",
                        accessToken: "", usesJellyfinEDL: false, resumeTicks: resumeTicks)
    }

    private func serverRequest(
        _ id: String, kind: ServerKind, host: String = "media.test", user: String = "user", account: String = "account",
        token: String = "token"
    ) -> PlaybackRequest {
        PlaybackRequest(title: id, itemID: id, serverURL: URL(string: "https://\(host)"), userID: user,
                        authorization: "profile", accessToken: token, usesJellyfinEDL: kind == .jellyfin,
                        isEpisode: true, serverKind: kind, accountID: account)
    }
}
