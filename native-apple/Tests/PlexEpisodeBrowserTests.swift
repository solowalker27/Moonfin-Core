import AVFoundation
import Foundation
import MediaToolbox
import Synchronization
import XCTest
@testable import MoonfinNative

@MainActor
final class PlexEpisodeBrowserTests: XCTestCase {
    // packages/server_plex/test/plex_items_api_test.dart and lib/ui/screens/playback/episode_browser.dart
    func testAuthorizedPlexEpisodeScopeBindsCurrentProfileServerAndExactSeries() async throws {
        let url = try XCTUnwrap(URL(string: "https://media.example.invalid/plex"))
        let viewer = profile(at: url)
        let request = try playback(originalEpisode(), account: viewer)
        let scope = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: request, session: viewer))
        XCTAssertEqual(scope.context.seriesID, "70")
        XCTAssertEqual(scope.context.seasonID, "71")
        XCTAssertEqual(scope.currentID, "81")
        let next = MediaItem(id: "92", name: "Station Echo", type: "Episode", seriesID: scope.context.seriesID, seasonID: "72")
        XCTAssertTrue(scope.permitsTrackCarry(to: try playback(next, account: viewer)))
        XCTAssertFalse(scope.permitsTrackCarry(to: request))
        let foreign = MediaItem(id: "93", name: "Different Series", type: "Episode", seriesID: "other", seasonID: "72")
        XCTAssertFalse(scope.permitsTrackCarry(to: try playback(foreign, account: viewer)))
        XCTAssertFalse(scope.permitsTrackCarry(to: try playback(next, account: profile(at: url, token: "changed"))))
        var explicit = try playback(next, account: viewer)
        var preplay = PlaybackTrackSelection()
        preplay.audioIndex = 99
        explicit.trackSelection = preplay
        XCTAssertFalse(scope.permitsTrackCarry(to: explicit))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: profile(at: url, user: "other-viewer")))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: profile(at: url, token: "other-token")))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: profile(at: url, token: "")))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: profile(at: url, device: "other-device")))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: profile(at: url.appending(path: "other-server"))))
    }

    func testManualCappedEpisodeSelectionBindsFreshFileAndScopeWithoutChangingItsBookmark() throws {
        let url = try XCTUnwrap(URL(string: "https://media.example.invalid/plex"))
        let viewer = profile(at: url)
        let original = try playback(originalEpisode(), account: viewer)
        let scope = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: original, session: viewer))
        let next = MediaItem(id: "92", name: "Station Echo", type: "Episode", seriesID: scope.context.seriesID, seasonID: "72")
        let file = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: "25", partID: 42, key: "/library/parts/42/next.mp4"))
        let chosen = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: "Japanese"))
        let cap = 4_000_000
        let bookmark: Int64 = 650_000_000
        var authorized = try playback(next, account: viewer, resumeTicks: bookmark, rendition: file.sourceID)
        authorized.maxStreamingBitrate = cap
        authorized.plexDirectEpisodeFile = file
        XCTAssertEqual(scope.cappedPlexFile(for: authorized, previousBitrate: cap), file)

        var changed = try playback(next, account: profile(at: url, token: "changed"), rendition: file.sourceID)
        changed.maxStreamingBitrate = cap
        changed.plexDirectEpisodeFile = file
        XCTAssertNil(scope.cappedPlexFile(for: changed, previousBitrate: cap))
        changed = authorized
        changed.episodeContext = PlaybackEpisodeContext(item: MediaItem(id: next.id, name: next.name, type: "Episode", seriesID: "different"))
        XCTAssertNil(scope.cappedPlexFile(for: changed, previousBitrate: cap))
        changed = authorized
        changed.mediaSourceID = "26"
        XCTAssertNil(scope.cappedPlexFile(for: changed, previousBitrate: cap))
        changed = authorized
        changed.plexDirectEpisodeFile = nil
        XCTAssertNil(scope.cappedPlexFile(for: changed, previousBitrate: cap))
        XCTAssertNil(scope.cappedPlexFile(for: authorized, previousBitrate: 8_000_000))
        changed = authorized
        var preplay = PlaybackTrackSelection()
        preplay.audioIndex = 42
        changed.trackSelection = preplay
        XCTAssertNil(scope.cappedPlexFile(for: changed, previousBitrate: cap))

        let following = try playback(MediaItem(id: "93", name: "Next", type: "Episode", seriesID: scope.context.seriesID),
                                     account: viewer)
        var queue = PlaybackQueue(request: original)
        XCTAssertFalse(queue.replaceSeason(with: [changed], startingAt: 1, requiringCappedPlexFile: file, carryingPlexTracks: .init(audio: chosen)))
        XCTAssertTrue(queue.replaceSeason(with: [authorized, following], startingAt: 0,
                                          requiringCappedPlexFile: file, carryingPlexTracks: .init(audio: chosen)))
        XCTAssertEqual(queue.current.resumeTicks, bookmark)
        XCTAssertEqual(queue.current.requiredPlexNextUpFile, file)
        XCTAssertEqual(queue.current.requiredPlexNextUpAudio, chosen)
        XCTAssertFalse(queue.current.requiredPlexNextUpSubtitleOff)
        XCTAssertNil(queue.current.requiredPlexNextUpSidecar)
        XCTAssertNil(queue.current.requiredPlexNextUpEmbedded)
        XCTAssertEqual(queue.upcoming.map(\.itemID), [following.itemID])
        let differentFile = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: "25", partID: 43, key: "/library/parts/43/other.mp4"))
        XCTAssertFalse(queue.replaceSeason(with: [authorized], startingAt: 0,
                                           requiringCappedPlexFile: differentFile, carryingPlexTracks: .init(subtitle: .off)))
        XCTAssertTrue(queue.replaceSeason(with: [authorized, following], startingAt: 0,
                                          requiringCappedPlexFile: file, carryingPlexTracks: .init(audio: chosen, subtitle: .off)))
        XCTAssertEqual(queue.current.resumeTicks, bookmark)
        XCTAssertEqual(queue.current.requiredPlexNextUpFile, file)
        XCTAssertEqual(queue.current.requiredPlexNextUpAudio, chosen)
        XCTAssertTrue(queue.current.requiredPlexNextUpSubtitleOff)
        XCTAssertNil(queue.current.requiredPlexNextUpSidecar)
        XCTAssertNil(queue.current.requiredPlexNextUpEmbedded)

        let full = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: "Japanese Full"))
        let forced = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: "Japanese Forced", isForced: true))
        for ineligible: PlaybackEpisodeTrackSelection.Subtitle in [.track(forced), .plexEmbedded(forced)] {
            XCTAssertTrue(queue.replaceSeason(with: [authorized], startingAt: 0, requiringCappedPlexFile: file,
                                              carryingPlexTracks: .init(audio: chosen, subtitle: ineligible)))
            XCTAssertNil(queue.current.requiredPlexNextUpSidecar)
            XCTAssertNil(queue.current.requiredPlexNextUpEmbedded)
            XCTAssertFalse(queue.current.requiredPlexNextUpSubtitleOff)
        }

        XCTAssertTrue(queue.replaceSeason(with: [authorized, following], startingAt: 0, requiringCappedPlexFile: file,
                                          carryingPlexTracks: .init(audio: chosen, subtitle: .track(full))))
        XCTAssertEqual(queue.current.resumeTicks, bookmark)
        XCTAssertEqual(queue.current.requiredPlexNextUpFile, file)
        XCTAssertEqual(queue.current.requiredPlexNextUpAudio, chosen)
        XCTAssertEqual(queue.current.requiredPlexNextUpSidecar, full)
        XCTAssertFalse(queue.current.requiredPlexNextUpSubtitleOff)

        let embedded = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "fr", title: "French Full"))
        XCTAssertTrue(queue.replaceSeason(with: [authorized, following], startingAt: 0, requiringCappedPlexFile: file,
                                          carryingPlexTracks: .init(audio: chosen, subtitle: .plexEmbedded(embedded))))
        XCTAssertEqual(queue.current.resumeTicks, bookmark)
        XCTAssertEqual(queue.current.requiredPlexNextUpFile, file)
        XCTAssertEqual(queue.current.requiredPlexNextUpAudio, chosen)
        XCTAssertEqual(queue.current.requiredPlexNextUpEmbedded, embedded)
        XCTAssertNil(queue.current.requiredPlexNextUpSidecar)
        XCTAssertFalse(queue.current.requiredPlexNextUpSubtitleOff)
        XCTAssertTrue(queue.playUpcoming(at: 0))
        XCTAssertNil(queue.current.requiredPlexNextUpEmbedded)
        XCTAssertNil(queue.current.requiredPlexNextUpFile)
        XCTAssertNil(queue.current.requiredPlexNextUpAudio)
        XCTAssertFalse(queue.current.requiredPlexNextUpSubtitleOff)
        XCTAssertTrue(queue.replaceSeason(with: [authorized], startingAt: 0, carryingPlexTracks: .init(subtitle: .off)))
        XCTAssertFalse(queue.current.requiredPlexNextUpSubtitleOff, "An unverified file must retain its ordinary caption policy.")
        XCTAssertTrue(queue.replaceSeason(with: [authorized], startingAt: 0, carryingPlexTracks: .init(subtitle: .track(full))))
        XCTAssertNil(queue.current.requiredPlexNextUpSidecar)
        XCTAssertTrue(queue.replaceSeason(with: [authorized], startingAt: 0,
                                          carryingPlexTracks: .init(subtitle: .plexEmbedded(embedded))))
        XCTAssertNil(queue.current.requiredPlexNextUpEmbedded)
    }

    #if os(iOS)
    func testManualDirectMixedSelectionPinsTheAuthorizedOriginalAndRetainsTheBookmark() throws {
        let address = try XCTUnwrap(URL(string: "https://media.example.invalid/plex"))
        let viewer = profile(at: address)
        let bookmark: Int64 = 650_000_000
        let file = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: "31", partID: 51, key: "/library/parts/51/show.mp4"))
        var single = try playback(originalEpisode(), account: viewer, resumeTicks: bookmark, rendition: file.sourceID)
        single.plexDirectEpisodeFile = file
        let browser = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: single, session: viewer))
        let other = MediaItem(id: "92", name: "Station Echo", type: "Episode", seriesID: browser.context.seriesID, seasonID: "72")
        let files = try [52, 53].map { (id: Int) in
            try XCTUnwrap(PlexPreplayFile(partID: id, key: "/library/parts/\(id)/show.mp4"))
        }
        let split = try XCTUnwrap(PlexSplitEpisode(sourceID: "32", files: files))
        var multiple = try playback(other, account: viewer, resumeTicks: bookmark, rendition: split.sourceID)
        multiple.plexSplitEpisode = split

        let toSplit = try XCTUnwrap(browser.directPlexEpisodeHandoff(from: single, to: multiple))
        XCTAssertEqual(toSplit.previous, .file(file))
        XCTAssertEqual(toSplit.selected, .split(split))
        let reverseBrowser = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: multiple, session: viewer))
        let toSingle = try XCTUnwrap(reverseBrowser.directPlexEpisodeHandoff(from: multiple, to: single))
        XCTAssertEqual(toSingle.previous, .split(split))
        XCTAssertEqual(toSingle.selected, .file(file))

        var staleDevice = multiple
        staleDevice.deviceID = "different-device"
        var wrongVersion = multiple
        wrongVersion.mediaSourceID = "39"
        var capped = multiple
        capped.maxStreamingBitrate = 4_000_000
        var explicit = multiple
        var draft = PlaybackTrackSelection()
        draft.audioIndex = 7
        explicit.trackSelection = draft
        var ambiguousShape = multiple
        ambiguousShape.plexDirectEpisodeFile = file
        let another = MediaItem(id: "93", name: "Station Echo Extended", type: "Episode", seriesID: browser.context.seriesID)
        let anotherFile = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: "39", partID: 54, key: "/library/parts/54/show.mp4"))
        var anotherSingle = try playback(another, account: viewer, resumeTicks: bookmark, rendition: anotherFile.sourceID)
        anotherSingle.plexDirectEpisodeFile = anotherFile
        for target in [single, staleDevice, wrongVersion, capped, explicit, ambiguousShape, anotherSingle] {
            XCTAssertNil(browser.directPlexEpisodeHandoff(from: single, to: target))
        }

        let wrongPart = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: file.sourceID, partID: 56, key: "/library/parts/56/show.mp4"))
        let reordered = try XCTUnwrap(PlexSplitEpisode(sourceID: split.sourceID, files: Array(files.reversed())))
        var queue = PlaybackQueue(request: single)
        XCTAssertFalse(queue.replaceSeason(with: [multiple], startingAt: 0, requiringDirectPlexOriginal: .split(reordered)))
        XCTAssertTrue(queue.replaceSeason(with: [multiple], startingAt: 0, requiringDirectPlexOriginal: toSplit.selected))
        XCTAssertEqual(queue.current.resumeTicks, bookmark)
        XCTAssertEqual(queue.current.requiredPlexDirectSplitEpisode, split)
        XCTAssertNil(queue.current.requiredPlexCappedSplitEpisode)
        XCTAssertNil(queue.current.requiredPlexNextUpFile)
        XCTAssertFalse(queue.replaceSeason(with: [single], startingAt: 0, requiringDirectPlexOriginal: .file(wrongPart)))
        XCTAssertTrue(queue.replaceSeason(with: [single], startingAt: 0, requiringDirectPlexOriginal: toSingle.selected,
                                          carryingPlexTracks: .init(subtitle: .off)))
        XCTAssertEqual(queue.current.resumeTicks, bookmark)
        XCTAssertEqual(queue.current.requiredPlexNextUpFile, file)
        XCTAssertNil(queue.current.requiredPlexDirectSplitEpisode)
        XCTAssertNil(queue.plexNextUpTracks)
        queue.restartCurrent()
        XCTAssertNil(queue.current.requiredPlexNextUpFile)
    }

    func testManualDirectSplitSelectionPinsOnlyAuthorizedOriginalsAtTheSavedBookmark() throws {
        let address = try XCTUnwrap(URL(string: "https://media.example.invalid/plex"))
        let viewer = profile(at: address)
        let oldFiles = try [44, 45].map { (id: Int) in
            try XCTUnwrap(PlexPreplayFile(partID: id, key: "/library/parts/\(id)/original.mp4"))
        }
        let oldSplit = try XCTUnwrap(PlexSplitEpisode(sourceID: "24", files: oldFiles))
        var original = try playback(originalEpisode(), account: viewer, rendition: oldSplit.sourceID)
        original.plexSplitEpisode = oldSplit
        let browser = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: original, session: viewer))
        XCTAssertEqual(browser.directPlexOriginal(for: original), .split(oldSplit))

        let next = MediaItem(id: "92", name: "Station Echo", type: "Episode", seriesID: browser.context.seriesID, seasonID: "72")
        let first = try XCTUnwrap(PlexPreplayFile(partID: 41, key: "/library/parts/41/first.mp4"))
        let second = try XCTUnwrap(PlexPreplayFile(partID: 42, key: "/library/parts/42/second.mp4"))
        let split = try XCTUnwrap(PlexSplitEpisode(sourceID: "25", files: [first, second]))
        let reordered = try XCTUnwrap(PlexSplitEpisode(sourceID: "25", files: [second, first]))
        let bookmark: Int64 = 650_000_000
        var chosen = try playback(next, account: viewer, resumeTicks: bookmark, rendition: split.sourceID)
        chosen.plexSplitEpisode = split
        XCTAssertEqual(browser.directPlexOriginal(for: chosen), .split(split))

        var stale = try playback(next, account: profile(at: address, token: "another-profile"), rendition: split.sourceID)
        stale.plexSplitEpisode = split
        var wrongVersion = chosen
        wrongVersion.mediaSourceID = "26"
        var wrongSeries = chosen
        wrongSeries.episodeContext = PlaybackEpisodeContext(item: MediaItem(id: next.id, name: next.name, type: "Episode", seriesID: "foreign"))
        var capped = chosen
        capped.maxStreamingBitrate = 4_000_000
        var explicit = chosen
        var tracks = PlaybackTrackSelection()
        tracks.audioIndex = 7
        explicit.trackSelection = tracks
        for request in [stale, wrongVersion, wrongSeries, capped, explicit] {
            XCTAssertNil(browser.directPlexOriginal(for: request))
        }

        let following = try playback(MediaItem(id: "93", name: "Next", type: "Episode", seriesID: browser.context.seriesID), account: viewer)
        var queue = PlaybackQueue(request: original)
        XCTAssertFalse(queue.replaceSeason(with: [chosen], startingAt: 0, requiringDirectPlexOriginal: .split(reordered)))
        XCTAssertFalse(queue.replaceSeason(with: [capped], startingAt: 0, requiringDirectPlexOriginal: .split(split)))
        XCTAssertFalse(queue.replaceSeason(with: [explicit], startingAt: 0, requiringDirectPlexOriginal: .split(split)))
        XCTAssertTrue(queue.replaceSeason(with: [chosen, following], startingAt: 0, requiringDirectPlexOriginal: .split(split)))
        XCTAssertEqual(queue.current.itemID, next.id)
        XCTAssertEqual(queue.current.resumeTicks, bookmark)
        XCTAssertEqual(queue.current.requiredPlexDirectSplitEpisode, split)
        XCTAssertNil(queue.current.requiredPlexCappedSplitEpisode)
        XCTAssertNil(queue.current.requiredPlexNextUpFile)
        XCTAssertNil(queue.current.trackSelection)
        XCTAssertTrue(queue.playUpcoming(at: 0))
        XCTAssertNil(queue.current.requiredPlexDirectSplitEpisode)
    }
    #endif

    func testManualCappedSplitEpisodePinsOnlyTheFreshSameProfileRenditionAndBookmark() throws {
        let address = try XCTUnwrap(URL(string: "https://media.example.invalid/plex"))
        let viewer = profile(at: address)
        let original = try playback(originalEpisode(), account: viewer)
        let browser = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: original, session: viewer))
        let next = MediaItem(id: "92", name: "Station Echo", type: "Episode", seriesID: browser.context.seriesID, seasonID: "72")
        let first = try XCTUnwrap(PlexPreplayFile(partID: 41, key: "/library/parts/41/first.mp4"))
        let second = try XCTUnwrap(PlexPreplayFile(partID: 42, key: "/library/parts/42/second.mp4"))
        let split = try XCTUnwrap(PlexSplitEpisode(sourceID: "25", files: [first, second]))
        XCTAssertNil(PlexSplitEpisode(sourceID: "25", files: [first, first]))
        XCTAssertNil(PlexSplitEpisode(sourceID: "25", files: [second]))
        let reordered = try XCTUnwrap(PlexSplitEpisode(sourceID: "25", files: [second, first]))
        let bookmark: Int64 = 650_000_000
        let cap = 4_000_000
        var authorized = try playback(next, account: viewer, resumeTicks: bookmark, rendition: split.sourceID)
        authorized.maxStreamingBitrate = cap
        authorized.plexSplitEpisode = split
        XCTAssertEqual(browser.cappedPlexSplitEpisode(for: authorized, previousBitrate: cap), split)
        XCTAssertNil(browser.cappedPlexSplitEpisode(for: authorized, previousBitrate: 8_000_000))
        var changed = try playback(next, account: profile(at: address, token: "stale-token"), rendition: split.sourceID)
        changed.maxStreamingBitrate = cap
        changed.plexSplitEpisode = split
        XCTAssertNil(browser.cappedPlexSplitEpisode(for: changed, previousBitrate: cap))
        changed = authorized
        changed.mediaSourceID = "26"
        XCTAssertNil(browser.cappedPlexSplitEpisode(for: changed, previousBitrate: cap))
        changed = authorized
        changed.episodeContext = PlaybackEpisodeContext(item: MediaItem(id: next.id, name: next.name, type: "Episode", seriesID: "foreign"))
        XCTAssertNil(browser.cappedPlexSplitEpisode(for: changed, previousBitrate: cap))
        changed = authorized
        var explicit = PlaybackTrackSelection()
        explicit.audioIndex = 82
        changed.trackSelection = explicit
        XCTAssertNil(browser.cappedPlexSplitEpisode(for: changed, previousBitrate: cap))

        var queue = PlaybackQueue(request: original)
        XCTAssertFalse(queue.replaceSeason(with: [authorized], startingAt: 0, requiringCappedPlexSplit: reordered))
        let following = try playback(MediaItem(id: "93", name: "Next", type: "Episode", seriesID: browser.context.seriesID),
                                     account: viewer)
        let audio = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: "Japanese"))
        XCTAssertTrue(queue.replaceSeason(with: [authorized, following], startingAt: 0, requiringCappedPlexSplit: split,
                                          carryingPlexTracks: .init(audio: audio, subtitle: .off)))
        XCTAssertEqual(queue.current.resumeTicks, bookmark)
        XCTAssertEqual(queue.current.requiredPlexCappedSplitEpisode, split)
        XCTAssertNil(queue.current.requiredPlexNextUpFile)
        XCTAssertNil(queue.current.requiredPlexNextUpAudio)
        XCTAssertFalse(queue.current.requiredPlexNextUpSubtitleOff)
        XCTAssertTrue(queue.playUpcoming(at: 0))
        XCTAssertNil(queue.current.requiredPlexCappedSplitEpisode)
    }

    func testCappedSplitEncoderProofBindsExactGraphSelectedPartSessionAndSavedAudio() throws {
        let first = try XCTUnwrap(PlexPreplayFile(partID: 41, key: "/library/parts/41/first.mp4"))
        let second = try XCTUnwrap(PlexPreplayFile(partID: 42, key: "/library/parts/42/second.mp4"))
        let split = try XCTUnwrap(PlexSplitEpisode(sourceID: "25", files: [first, second]))
        let encoder = "E24A9F76-2183-40DE-905D-80FCB2E5FE28"

        func decision(item: String? = "92", version: String? = "25", parts: [Int] = [41, 42],
                      selected: Set<Int> = [42], session: String? = nil, bitrate: Int = 3000,
                      audio: Int = 79) throws -> Data {
            let streams: [[String: Any]] = [["streamType": 1, "bitrate": bitrate, "decision": "transcode"],
                                             ["streamType": 2, "id": audio, "selected": true]]
            let children: [[String: Any]] = parts.map { ["id": $0, "decision": "transcode",
                                                      "selected": selected.contains($0), "Stream": streams] }
            var media: [String: Any] = ["Part": children, "protocol": "hls"]
            media["id"] = version
            var metadata: [String: Any] = ["Media": [media]]
            metadata["ratingKey"] = item
            return try JSONSerialization.data(withJSONObject: [
                "MediaContainer": ["Metadata": [metadata], "resourceSession": session ?? encoder]
            ])
        }

        func confirmed(_ data: Data) -> Bool {
            PlexStreamClient.confirmsCappedSplitEpisodeDecision(data, itemID: "92", split: split, index: 1,
                                                               sessionID: encoder, bitrate: 4_000_000, savedAudioID: 79)
        }
        XCTAssertTrue(confirmed(try decision()))
        XCTAssertFalse(confirmed(try decision(item: nil)))
        XCTAssertFalse(confirmed(try decision(item: "95")))
        XCTAssertFalse(confirmed(try decision(version: nil)))
        XCTAssertFalse(confirmed(try decision(version: "28")))
        XCTAssertFalse(confirmed(try decision(parts: [42, 41])))
        XCTAssertFalse(confirmed(try decision(parts: [42, 42])))
        XCTAssertFalse(confirmed(try decision(selected: [41])))
        XCTAssertFalse(confirmed(try decision(selected: [41, 42])))
        XCTAssertFalse(confirmed(try decision(session: UUID().uuidString)))
        XCTAssertFalse(confirmed(try decision(bitrate: 4500)))
        XCTAssertFalse(confirmed(try decision(audio: 80)))
    }

    func testStrictPlexEpisodeSwitchReleasesOldTimelineAndUsesFreshPartAndItsDefaultSubtitle() async throws {
        let address = try fixture("MOONFIN_PLEX_EPISODE_BROWSER_FIXTURE_URL")
        let viewer = profile(at: address)
        let originalRequest = try playback(originalEpisode(), account: viewer, resumeTicks: 20_000_000)
        let original = NativePlayerSession(request: originalRequest)
        defer { original.stop() }
        await original.start()
        try await wait("The current Plex part never played.") {
            original.subtitleText == "Captions from First Signal" && original.navigationPosition >= 2 && audioLanguage(in: original) == "en"
        }
        let originalReporterID = try XCTUnwrap(original.resolvedPlaySessionID)
        XCTAssertEqual(original.selectedExternalSubtitle, 2)
        let originalPlayerItem = try XCTUnwrap(original.player.currentItem)

        let scope = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: originalRequest, session: viewer))
        let browser = PlaybackEpisodeBrowser(request: scope, policy: KidsModePolicy(enabled: false), isCurrent: { true })
        browser.open(scope, policy: KidsModePolicy(enabled: false))
        defer { browser.close() }
        try await wait("Plex did not return the eligible seasons and current episode.") {
            browser.seasons.map(\.id) == ["71", "72"] && browser.episodes?.map(\.id) == ["81"]
        }
        browser.selectSeason("72")
        try await wait("Plex did not return the authorized destination season.") {
            browser.episodes?.map(\.id) == ["93", "92"]
        }
        do {
            _ = try await browser.confirmEpisode("93")
            XCTFail("A Plex episode denied by the authorized detail call was selectable.")
        } catch {
            XCTAssertTrue(original.player.currentItem === originalPlayerItem)
        }
        let beforePick = try await receipt(at: address)
        XCTAssertTrue(beforePick.events.contains { $0.kind == "deny" && $0.item == "93" })
        XCTAssertFalse(beforePick.events.contains { $0.kind == "stopped" || $0.item == "94" || $0.item == "95" })

        let choice = try await browser.confirmEpisode("92")
        let episode = choice.episodes[choice.index]
        XCTAssertEqual(episode.id, "92")
        XCTAssertEqual(episode.userData?.positionTicks, 70_000_000)
        XCTAssertEqual(episode.seasonContextID, "72")
        await original.stopAndWaitForReporting()

        let replacement = NativePlayerSession(request: try playback(episode, account: viewer,
                                                                      resumeTicks: episode.userData?.positionTicks ?? 0))
        defer { replacement.stop() }
        await replacement.start()
        try await wait("Plex did not play its new part with the incoming Spanish default.") {
            replacement.subtitleText == "Captions from Station Echo" && replacement.navigationPosition >= 7
                && audioLanguage(in: replacement) == "ja"
        }
        let newItem = try XCTUnwrap(replacement.player.currentItem)
        let newAsset = try XCTUnwrap(newItem.asset as? AVURLAsset)
        XCTAssertEqual(newAsset.url.path(), "/plex/library/parts/921/clip.mp4")
        XCTAssertEqual(replacement.selectedExternalSubtitle, 4)
        let replacementReporterID = try XCTUnwrap(replacement.resolvedPlaySessionID)
        XCTAssertNotEqual(replacementReporterID, originalReporterID)
        try await waitForTimeline(at: address) { $0.kind == "playing" && $0.item == "92" }

        let completed = try await receipt(at: address)
        let preflight = try XCTUnwrap(completed.events.firstIndex { $0.kind == "preflight" && $0.item == "92" })
        let stop = try XCTUnwrap(completed.events.firstIndex { $0.kind == "stopped" && $0.item == "81" })
        let resolve = try XCTUnwrap(completed.events.firstIndex { $0.kind == "resolve" && $0.item == "92" })
        let start = try XCTUnwrap(completed.events.first { $0.kind == "playing" && $0.item == "92" })
        XCTAssertLessThan(preflight, stop)
        XCTAssertLessThan(stop, resolve)
        XCTAssertEqual(completed.events[preflight].oldStopped, false)
        XCTAssertEqual(completed.events[stop].session, originalReporterID)
        XCTAssertEqual(completed.events[resolve].oldStopped, true)
        XCTAssertEqual(start.session, replacementReporterID)
        XCTAssertEqual(Double(start.time ?? 0), 7_000, accuracy: 100)
        XCTAssertEqual(Set(completed.events.filter { $0.kind == "part" }.compactMap(\.item)), ["810", "921"])
        XCTAssertEqual(completed.events.filter { $0.kind == "caption" }.compactMap(\.item), ["801", "902"])
        XCTAssertFalse(completed.events.contains { $0.kind == "unavailable-part" })
        await replacement.stopAndWaitForReporting()
    }

    func testStockPlexPlaysRealPartsFromDifferentAuthorizedSeasons() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_EPISODE_BROWSER_URL")
        let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
        let catalog = MediaServer(session: viewer)
        let libraries = try await catalog.page(.libraries).items
        let library = try XCTUnwrap(libraries.first { $0.name == "Moonfin Plex Episode Fixture" })
        let titles = try await catalog.page(.items(parentID: library.id, startIndex: 0, sort: .title, filter: .all)).items
        let show = try XCTUnwrap(titles.first { $0.name == "Moonfin Plex Episode Fixture" && $0.type == "Series" })
        let seasons = try await catalog.page(.seasons(show.id)).items
        let firstSeason = try XCTUnwrap(seasons.first { $0.indexNumber == 1 })
        let secondSeason = try XCTUnwrap(seasons.first { $0.indexNumber == 2 })
        let firstSeasonRows = try await catalog.page(.episodes(seriesID: show.id, seasonID: firstSeason.id)).items
        let first = try XCTUnwrap(firstSeasonRows.first { $0.indexNumber == 1 })
        let originalRequest = try playback(first, account: viewer)
        let original = NativePlayerSession(request: originalRequest)
        defer { original.stop() }
        await original.start()
        try await wait("The first real Plex episode did not start.") {
            original.player.currentItem?.status == .readyToPlay && original.navigationPosition > 0.1
        }
        let originalAsset = try XCTUnwrap(original.player.currentItem?.asset as? AVURLAsset)

        let scope = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: originalRequest, session: viewer))
        let browser = PlaybackEpisodeBrowser(request: scope, policy: KidsModePolicy(enabled: false), isCurrent: { true })
        browser.open(scope, policy: KidsModePolicy(enabled: false))
        defer { browser.close() }
        try await wait("The browser did not load the real Plex season list.") {
            browser.seasons.contains { $0.id == secondSeason.id } && browser.episodes?.contains { $0.id == first.id } == true
        }
        browser.selectSeason(secondSeason.id)
        try await wait("The second stock Plex season did not load.") { browser.episodes?.isEmpty == false }
        let second = try XCTUnwrap(browser.episodes?.first { $0.indexNumber == 1 })
        XCTAssertEqual(second.seriesID, show.id)
        XCTAssertEqual(second.seasonID, secondSeason.id)
        let selection = try await browser.confirmEpisode(second.id)
        let authorized = selection.episodes[selection.index]
        let bookmark = try XCTUnwrap(authorized.userData?.positionTicks)
        XCTAssertEqual(Double(bookmark) / 10_000_000, 65, accuracy: 2)
        await original.stopAndWaitForReporting()
        let next = NativePlayerSession(request: try playback(authorized, account: viewer, resumeTicks: bookmark))
        defer { next.stop() }
        await next.start()
        let expectedPosition = Double(bookmark) / 10_000_000
        try await wait("The second stock Plex episode did not use its saved source position.") {
            next.player.currentItem?.status == .readyToPlay && next.navigationPosition > expectedPosition + 0.1
        }
        XCTAssertLessThan(next.navigationPosition, expectedPosition + 5)
        let newAsset = try XCTUnwrap(next.player.currentItem?.asset as? AVURLAsset)
        XCTAssertNotEqual(newAsset.url.path(), originalAsset.url.path())
        XCTAssertEqual(newAsset.url.host(), address.host())
        await next.stopAndWaitForReporting()
    }

    func testSeedStockPlexEpisodeAudioProfile() throws {
        let candidates = ["MOONFIN_STOCK_PLEX_EPISODE_EMBEDDED_CARRY_URL", "MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_CARRY_URL",
                          "MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_OFF_URL", "MOONFIN_STOCK_PLEX_EPISODE_AUDIO_URL",
                          "MOONFIN_STOCK_PLEX_NEXT_UP_URL", "MOONFIN_STOCK_PLEX_NEXT_UP_HELD_URL", "MOONFIN_STOCK_PLEX_NEXT_UP_REJECTED_URL",
                          "MOONFIN_STOCK_PLEX_NEXT_UP_AUDIO_URL", "MOONFIN_STOCK_PLEX_NEXT_UP_AMBIGUOUS_AUDIO_URL",
                          "MOONFIN_STOCK_PLEX_NEXT_UP_SUBTITLE_OFF_URL", "MOONFIN_STOCK_PLEX_NEXT_UP_SRT_URL",
                          "MOONFIN_STOCK_PLEX_NEXT_UP_AMBIGUOUS_SRT_URL", "MOONFIN_STOCK_PLEX_NEXT_UP_UNAVAILABLE_SRT_URL",
                          "MOONFIN_STOCK_PLEX_NEXT_UP_EMBEDDED_URL", "MOONFIN_STOCK_PLEX_NEXT_UP_AMBIGUOUS_EMBEDDED_URL",
                          "MOONFIN_STOCK_PLEX_NEXT_UP_FORCED_EMBEDDED_URL",
                          "MOONFIN_STOCK_PLEX_NEXT_UP_CAPPED_URL", "MOONFIN_STOCK_PLEX_NEXT_UP_CAPPED_RELEASE_REJECTED_URL",
                          "MOONFIN_STOCK_PLEX_CAPPED_AUDIO_SWITCH_URL", "MOONFIN_STOCK_PLEX_CAPPED_AUDIO_SWITCH_REJECTED_URL",
                          "MOONFIN_STOCK_PLEX_MANUAL_CAPPED_EPISODE_AUDIO_URL",
                          "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AUDIO_URL", "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AMBIGUOUS_AUDIO_URL",
                          "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_NAMED_SRT_URL", "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AMBIGUOUS_SRT_URL",
                          "MOONFIN_STOCK_PLEX_MANUAL_CAPPED_EMBEDDED_URL",
                          "MOONFIN_STOCK_PLEX_MANUAL_CAPPED_SPLIT_URL",
                          "MOONFIN_STOCK_PLEX_DIRECT_SPLIT_NEXT_UP_URL",
                          "MOONFIN_STOCK_PLEX_DIRECT_MIXED_NEXT_UP_URL",
                          "MOONFIN_STOCK_PLEX_MANUAL_DIRECT_MIXED_URL",
                          "MOONFIN_STOCK_PLEX_MANUAL_DIRECT_SPLIT_SUBTITLE_OFF_URL",
                          "MOONFIN_STOCK_PLEX_CAPPED_MIXED_NEXT_UP_URL",
                          "MOONFIN_STOCK_PLEX_MANUAL_CAPPED_MIXED_URL",
                          "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_URL", "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_AMBIGUOUS_URL",
                          "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_FORCED_URL", "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_REFUSED_URL",
                          "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AUDIO_RELEASE_REJECTED_URL",
                          "MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_AUDIO_PREFERENCE_REJECTED_URL"]
        let name = candidates.first { ProcessInfo.processInfo.environment[$0] != nil } ?? "MOONFIN_STOCK_PLEX_EPISODE_AUDIO_URL"
        let address = try fixture(name)
        let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
        let defaults = UserDefaults.standard
        var styles = NativeDetailStylePreferences(data: defaults.data(forKey: NativeDetailStylePreferences.storageKey) ?? Data())
        styles.set(.classic, for: viewer.accountID)
        defaults.set(styles.data, forKey: NativeDetailStylePreferences.storageKey)
        let timelineKey = VideoPlaybackTimePreferences.storageKey
        var timelinePreferences = VideoPlaybackTimePreferences(data: defaults.data(forKey: timelineKey) ?? Data())
        var timeline = timelinePreferences.layout(for: viewer.accountID)
        timeline.isEnabled = ProcessInfo.processInfo.environment["MOONFIN_STOCK_PLEX_EPISODE_TOOLBAR_TIMELINE"] == "YES"
        timelinePreferences.set(timeline, for: viewer.accountID)
        defaults.set(timelinePreferences.data, forKey: timelineKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(viewer)
        XCTAssertEqual(accounts.active, viewer)
    }

    func testStockPlexDirectEpisodesCarryTheSelectedAudioIntoTheNewPart() async throws {
        try await verifyStockPlexEpisodeAudio(fixture: "MOONFIN_STOCK_PLEX_EPISODE_AUDIO_URL",
                                             destinationLanguage: "ja", destinationTracks: 3)
    }

    func testStockPlexDirectEpisodesKeepTheIncomingDefaultForAmbiguousAudio() async throws {
        try await verifyStockPlexEpisodeAudio(fixture: "MOONFIN_STOCK_PLEX_EPISODE_AMBIGUOUS_AUDIO_URL",
                                             destinationLanguage: "en", destinationTracks: 4)
    }

    func testStockPlexDirectEpisodeRendersItsSavedDefaultAtTheOriginalBookmark() async throws {
        try await verifyStockDefaultCaption(fixture: "MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_OFF_URL")
    }

    func testStockPlexDirectEpisodeRendersItsEnglishDefaultWithFullAndForcedJapaneseOptions() async throws {
        try await verifyStockDefaultCaption(fixture: "MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_CARRY_URL")
    }

    private func verifyStockDefaultCaption(fixture name: String) async throws {
        let address = try fixture(name)
        let fixture = try await stockAudioReceipt(at: address)
        let destination = try XCTUnwrap(fixture.episodes.dropFirst().first)
        let cue = try XCTUnwrap(destination.cue)
        let caption = try XCTUnwrap(destination.caption)
        let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
        let result = try await MediaServer(session: viewer).page(.detail(destination.id))
        let item = try XCTUnwrap(result.items.first)
        let bookmark = try XCTUnwrap(item.userData?.positionTicks)
        XCTAssertEqual(Double(bookmark) / 10_000_000, 65, accuracy: 0.1)
        let session = NativePlayerSession(request: try playback(item, account: viewer, resumeTicks: bookmark))
        defer { session.stop() }
        await session.start()
        try await wait("The fresh destination did not render its real stock default SRT.") {
            session.navigationPosition > 65.1 && session.subtitleText == cue
        }
        XCTAssertNotNil(session.selectedExternalSubtitle)
        XCTAssertEqual(audioLanguage(in: session), "en")
        let events = try await stockAudioReceipt(at: address).events
        XCTAssertTrue(events.contains { $0.event == "caption" && $0.item == caption })
        XCTAssertFalse(events.contains { $0.event == "preference-write" })
        await session.stopAndWaitForReporting()
    }

    func testStockPlexDirectEpisodesCarryExplicitPrimaryOffWithTheChosenAudio() async throws {
        try await verifyStockPlexEpisodeAudio(fixture: "MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_OFF_URL",
                                             destinationLanguage: "ja", destinationTracks: 3,
                                             carriesPrimaryOff: true)
    }

    func testStockPlexDirectEpisodesCarryTheChosenSRTAndSkipTheForcedOption() async throws {
        try await verifyStockPlexEpisodeAudio(fixture: "MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_CARRY_URL",
                                             destinationLanguage: "ja", destinationTracks: 3, captionCarry: .chosen)
    }

    func testStockPlexDirectEpisodesKeepDefaultForAmbiguousSRT() async throws {
        try await verifyStockPlexEpisodeAudio(fixture: "MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_AMBIGUOUS_URL",
                                             destinationLanguage: "ja", destinationTracks: 3, captionCarry: .ambiguous)
    }

    func testStockPlexDirectEpisodesRestoreDefaultWhenChosenSRTFailsToLoad() async throws {
        try await verifyStockPlexEpisodeAudio(fixture: "MOONFIN_STOCK_PLEX_EPISODE_SUBTITLE_UNAVAILABLE_URL",
                                             destinationLanguage: "ja", destinationTracks: 3, captionCarry: .unavailable)
    }

    func testStockPlexDirectEpisodeRendersItsDefaultEmbeddedCaptionAtTheOriginalBookmark() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_EPISODE_EMBEDDED_CARRY_URL")
        let receipt = try await stockAudioReceipt(at: address)
        let to = try XCTUnwrap(receipt.episodes.last)
        let media = try XCTUnwrap(to.embedded)
        let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
        let page = try await MediaServer(session: viewer).page(.detail(to.id))
        let incoming = try XCTUnwrap(page.items.first)
        let rendition = try verifyStockEmbeddedRendition(incoming, expected: to)
        let bookmark = try XCTUnwrap(incoming.userData?.positionTicks)
        let expectedBookmark = try XCTUnwrap(to.bookmark)
        XCTAssertEqual(bookmark, Int64(expectedBookmark) * 10_000)
        let request = try playback(incoming, account: viewer, resumeTicks: bookmark, rendition: rendition)
        let session = NativePlayerSession(request: request)
        preferStockEmbeddedEnglish(in: session)
        defer { session.stop() }
        await session.start()
        try await wait("The bookmarked file did not begin playback with its native tracks.") { session.audioTracks.count == 3 }
        let japanese = try XCTUnwrap(session.audioTracks.first { $0.episodeIdentity?.language == "ja" })
        session.selectAudioTrack(japanese.id)
        let meter = try await observeStockEmbeddedCaptions(in: session, selectsStockDefault: true)
        try await wait("The saved full English MOV_TEXT track did not emit its authored native caption.") {
            session.navigationPosition > Double(expectedBookmark) / 1_000 + 0.1 && meter.contains(media.defaultCue)
        }
        XCTAssertEqual(embeddedSelection(in: session)?.language, "en")
        XCTAssertEqual(embeddedSelection(in: session)?.isForced, false)
        XCTAssertNil(session.episodeTrackSelection.subtitle)
        let events = try await stockAudioReceipt(at: address).events
        XCTAssertTrue(events.contains { $0.event == "part" && $0.item == to.part })
        XCTAssertEqual(events.first { $0.event == "playing" && $0.item == to.id }?.time, String(expectedBookmark))
        XCTAssertFalse(events.contains { $0.event == "caption" || $0.event == "preference-write" })
        await session.stopAndWaitForReporting()
    }

    func testStockPlexDirectEmbeddedChangesKeepTheItemAndPlaybackClock() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_EPISODE_EMBEDDED_CARRY_URL")
        let stock = try await stockAudioReceipt(at: address)
        let original = try XCTUnwrap(stock.episodes.first)
        let media = try XCTUnwrap(original.embedded)
        let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
        let source = try await MediaServer(session: viewer).item(original.id)
        let rendition = try verifyStockEmbeddedRendition(source, expected: original)
        let bookmark = try XCTUnwrap(source.userData?.positionTicks)
        XCTAssertEqual(bookmark, 620_000_000)
        let request = try playback(source, account: viewer, resumeTicks: bookmark, rendition: rendition)
        let session = NativePlayerSession(request: request)
        preferStockEmbeddedEnglish(in: session)
        let automatic = session.player.appliesMediaSelectionCriteriaAutomatically
        defer { session.stop() }
        await session.start()
        try await wait("Stock Direct Play did not load the exact original audio and legible options.") {
            session.navigationPosition >= 62 && session.audioTracks.count == 2
                && session.embeddedSubtitleTracks.contains { $0.episodeIdentity?.language == "fr" }
        }
        let item = try XCTUnwrap(session.player.currentItem)
        let logical = try XCTUnwrap(session.resolvedPlaySessionID)
        let japanese = try XCTUnwrap(session.audioTracks.first { $0.episodeIdentity?.language == "ja" })
        session.selectAudioTrack(japanese.id)
        let meter = try await observeStockEmbeddedCaptions(in: session)
        let english = try XCTUnwrap(session.embeddedSubtitleTracks.first {
            $0.episodeIdentity?.language == "en" && $0.episodeIdentity?.isForced == false
        })
        let french = try XCTUnwrap(session.embeddedSubtitleTracks.first {
            $0.episodeIdentity?.language == "fr" && $0.episodeIdentity?.isForced == false
        })
        session.selectEmbeddedSubtitle(english.id)
        session.setVideoPlaybackSpeed(.oneAndAHalf)
        await session.seekFromNavigation(to: 80.125)
        try await wait("The original full English caption and 1.5× source clock did not settle after the setup seek.") {
            meter.contains(media.defaultCue) && session.navigationPosition >= 82 && session.player.rate == 1.5
        }

        let before = session.navigationPosition
        print("Selecting full French on the current Direct item at \(before)s, rate \(session.player.rate).")
        session.selectEmbeddedSubtitle(french.id)
        XCTAssertEqual(embeddedSelection(in: session), french.episodeIdentity)
        let selected = try XCTUnwrap(french.episodeIdentity)
        XCTAssertEqual(session.episodeTrackSelection.subtitle, .plexEmbedded(selected))
        XCTAssertFalse(session.player.appliesMediaSelectionCriteriaAutomatically)
        try await wait("AVFoundation did not deliver the selected full French cue on the existing item.") {
            meter.contains(media.chosenCue)
        }
        XCTAssertTrue(session.player.currentItem === item)
        XCTAssertEqual(session.resolvedPlaySessionID, logical)
        XCTAssertEqual(session.player.rate, 1.5)
        XCTAssertEqual(audioLanguage(in: session), "ja")
        print("The existing Direct item delivered French at source \(session.navigationPosition)s, rate \(session.player.rate).")
        XCTAssertGreaterThanOrEqual(session.navigationPosition, before - 0.2)
        XCTAssertLessThan(session.navigationPosition, before + 5)

        session.player.pause()
        let paused = session.navigationPosition
        session.selectEmbeddedSubtitle(nil)
        XCTAssertNil(session.selectedEmbeddedSubtitle)
        XCTAssertEqual(session.episodeTrackSelection.subtitle, .off)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(session.player.timeControlStatus, .paused)
        XCTAssertEqual(session.navigationPosition, paused, accuracy: 0.2)

        session.selectEmbeddedSubtitle(french.id)
        XCTAssertEqual(session.player.timeControlStatus, .paused)
        XCTAssertEqual(session.navigationPosition, paused, accuracy: 0.2)
        let earlierCues = meter.count(media.chosenCue)
        await session.seekFromNavigation(to: 103.250)
        XCTAssertEqual(session.navigationPosition, 103.250, accuracy: 0.25)
        XCTAssertEqual(session.player.timeControlStatus, .paused)
        session.togglePlayback()
        try await wait("The same selected track did not deliver a fresh cue after the paused seek and resume.") {
            meter.count(media.chosenCue) > earlierCues && session.navigationPosition > 103.350 && session.player.rate == 1.5
        }
        XCTAssertTrue(session.player.currentItem === item)
        XCTAssertEqual(embeddedSelection(in: session), french.episodeIdentity)
        XCTAssertEqual(audioLanguage(in: session), "ja")
        if #available(iOS 27, tvOS 27, *) {
            let audioMeter = PlexEpisodeAudioMeter()
            try await audioMeter.observe(item, language: "ja")
            var live: [Double] = []
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(175))
                if audioMeter.frequency > 0 { live.append(audioMeter.frequency) }
            }
            item.audioMix = nil
            XCTAssertEqual(session.player.rate, 1.5)
            let decoded = try await PlexEpisodeAudioMeter().decodeSelectedPart(of: item, language: "ja", time: 103.5)
            print("Same-file Japanese audio sampled at \(live) Hz at 1.5×, original stream decoded \(decoded) Hz.")
            XCTAssertEqual(decoded, 660, accuracy: 80)
            XCTAssertGreaterThanOrEqual(live.count, 5, "The active Japanese track must deliver sustained audio output.")
        }

        await session.stopAndWaitForReporting()
        XCTAssertEqual(session.player.appliesMediaSelectionCriteriaAutomatically, automatic)
        let events = try await stockAudioReceipt(at: address).events
        let opens = events.filter { $0.event == "playing" && $0.item == original.id }
        XCTAssertEqual(opens.first?.time, "62000")
        XCTAssertEqual(Set(opens.compactMap(\.session)), [logical])
        XCTAssertEqual(events.filter { $0.event == "stopped" }.map(\.session), [logical])
        XCTAssertFalse(events.contains { $0.event == "caption" || $0.event == "preference-write" })
    }

    func testStockPlexDirectEpisodesCarryTheChosenNativeEmbeddedCaption() async throws {
        try await verifyStockPlexEpisodeAudio(fixture: "MOONFIN_STOCK_PLEX_EPISODE_EMBEDDED_CARRY_URL",
                                             destinationLanguage: "ja", destinationTracks: 3, embeddedCarry: .chosen)
    }

    func testStockPlexDirectEpisodesKeepDefaultForAmbiguousNativeEmbeddedCaptions() async throws {
        try await verifyStockPlexEpisodeAudio(fixture: "MOONFIN_STOCK_PLEX_EPISODE_EMBEDDED_AMBIGUOUS_URL",
                                             destinationLanguage: "ja", destinationTracks: 3, embeddedCarry: .ambiguous)
    }

    func testStockPlexNextUpDecodedAudioUsesTheFreshReorderedTrack() async throws {
        try await verifyStockNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_AUDIO_URL", selectsJapanese: true,
                                       expectedLanguage: "ja", expectedMatchingTracks: 1)
    }

    func testStockPlexNextUpDecodedAudioKeepsTheDefaultWhenAudioWasNotSelected() async throws {
        try await verifyStockNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_AUDIO_URL", selectsJapanese: false,
                                       expectedLanguage: "en", expectedMatchingTracks: 1)
    }

    func testStockPlexNextUpDecodedAudioKeepsTheDefaultForAmbiguousTracks() async throws {
        try await verifyStockNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_AMBIGUOUS_AUDIO_URL", selectsJapanese: true,
                                       expectedLanguage: "en", expectedMatchingTracks: 2)
    }

    func testCappedPlexEncoderReleaseRechecksOnlyARealActivePlaylistAfterOneStop() async throws {
        struct Event: Decodable {
            let action: String
            let status: Int
            let recordedAt: Double
        }

        let fixture = try fixture("MOONFIN_PLEX_ENCODER_RELEASE_FIXTURE_URL")
        let logical = "AE1B0439-E279-423E-9F3B-99EEACB07940"
        let encoder = "3CCD2979-A013-44F9-851C-801AE93B7B62"
        let outcomes: [(mode: String, accepted: Bool, statusCodes: [Int])] = [
            ("settles", true, [200, 200, 200, 404]),
            ("still-active", false, [200, 200, 200, 200]),
            ("unauthorized", false, [200, 200, 401]),
            ("forbidden", false, [200, 200, 403]),
            ("unavailable", false, [200, 200, 503]),
            ("other-body", false, [200, 200, 200]),
            ("already-absent", true, [200, 200, 404]),
            ("stop-refused", false, [200, 503]),
            ("timeline-refused", false, [503, 200]),
        ]
        for outcome in outcomes {
            let address = fixture.appending(path: outcome.mode)
            let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
            let client = PlexStreamClient(baseURL: address, deviceID: viewer.deviceID, token: viewer.token)
            let request = try playback(originalEpisode(), account: viewer)
            let stream = PlaybackServer.Stream(url: address, sourceID: nil, sessionID: logical, liveStreamID: nil,
                                               runtime: 120, method: "Transcode", encoderSessionID: encoder,
                                               verifiedPlexNextUpBitrate: 4_000_000)
            let released = await client.report(.stop, playback: request, stream: stream, seconds: 120,
                                               paused: false, confirmsEncoderRelease: true)
            XCTAssertEqual(released, outcome.accepted, outcome.mode)
            let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let events = try JSONDecoder().decode([Event].self, from: data)
            XCTAssertEqual(events.map(\.status), outcome.statusCodes, outcome.mode)
            let checks = Array(repeating: "playlist", count: outcome.statusCodes.count - 2)
            XCTAssertEqual(events.map(\.action), ["timeline", "stop"] + checks, outcome.mode)
            if events.count == 4 {
                XCTAssertGreaterThanOrEqual(events[3].recordedAt - events[2].recordedAt, 0.1, outcome.mode)
            }
        }
    }

    func testStockPlexCappedNextUpOffDisablesTheNativeLegibleChoice() async throws {
        try await verifyStockPlexCappedOffDisablesTheNativeLegibleChoice(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_CAPPED_URL")
    }

    func testStockPlexCappedManualOffDisablesTheNativeLegibleChoiceAtTheSavedBookmark() async throws {
        try await verifyStockPlexCappedOffDisablesTheNativeLegibleChoice(fixture: "MOONFIN_STOCK_PLEX_MANUAL_CAPPED_EPISODE_AUDIO_URL",
                                                                       usesSavedBookmark: true)
    }

    private func verifyStockPlexCappedOffDisablesTheNativeLegibleChoice(fixture name: String,
                                                                       usesSavedBookmark: Bool = false) async throws {
        let address = try fixture(name)
        let stock = try await stockAudioReceipt(at: address)
        let destination = try XCTUnwrap(stock.episodes.last)
        let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
        let page = try await MediaServer(session: viewer).page(.detail(destination.id))
        let episode = try XCTUnwrap(page.items.first)
        let bookmark = usesSavedBookmark ? try XCTUnwrap(episode.userData?.positionTicks) : 0
        if usesSavedBookmark { XCTAssertEqual(bookmark, 650_000_000) }
        var request = try playback(episode, account: viewer, resumeTicks: bookmark)
        request.maxStreamingBitrate = 4_000_000
        let file = try XCTUnwrap(episode.mediaSources?.first?.plexDirectEpisodeFile)
        if usesSavedBookmark {
            request.plexDirectEpisodeFile = file
            var queue = PlaybackQueue(request: try playback(originalEpisode(), account: viewer))
            XCTAssertTrue(queue.replaceSeason(with: [request], startingAt: 0,
                                              requiringCappedPlexFile: file, carryingPlexTracks: .init(subtitle: .off)))
            request = queue.current
        } else {
            request.requiredPlexNextUpFile = file
            request.requiredPlexNextUpSubtitleOff = true
        }
        let player = NativePlayerSession(request: request)
        defer { player.stop() }
        player.player.appliesMediaSelectionCriteriaAutomatically = true
        await player.start()
        let resume = Double(bookmark) / 10_000_000
        try await wait("The actual capped HLS successor did not play through its source bookmark.") {
            player.navigationPosition > resume + 1
        }
        let item = try XCTUnwrap(player.player.currentItem)
        let group = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let legible = try XCTUnwrap(group, "Stock capped HLS provides the native CC selection group.")
        XCTAssertFalse(legible.options.isEmpty)
        XCTAssertFalse(player.player.appliesMediaSelectionCriteriaAutomatically)
        try await Task.sleep(for: .milliseconds(1_400))
        XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: legible))
        XCTAssertNil(player.selectedExternalSubtitle)
        XCTAssertNil(player.selectedEmbeddedSubtitle)
        XCTAssertNil(player.subtitleText)
        let events = try await stockAudioReceipt(at: address).events
        XCTAssertFalse(events.contains { $0.event == "caption" || $0.event == "preference-write" })
        if usesSavedBookmark {
            XCTAssertEqual(events.first { $0.event == "playing" && $0.item == destination.id }?.time, "65000")
        }
        await player.stopAndWaitForReporting()
        XCTAssertTrue(player.player.appliesMediaSelectionCriteriaAutomatically)
    }

    func testStockPlexCappedManualNamedSRTDisablesNativeLegibleSelectionAtTheSavedBookmark() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_MANUAL_CAPPED_EPISODE_AUDIO_URL")
        let stock = try await stockAudioReceipt(at: address)
        let first = try XCTUnwrap(stock.episodes.first)
        let destination = try XCTUnwrap(stock.episodes.last)
        let original = try XCTUnwrap(first.alternates?.first { !$0.forced })
        let chosen = try XCTUnwrap(destination.alternates?.first { !$0.forced })
        let cue = try XCTUnwrap(chosen.cue)
        let identity = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: original.title))
        let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
        let page = try await MediaServer(session: viewer).page(.detail(destination.id))
        let episode = try XCTUnwrap(page.items.first)
        let bookmark = try XCTUnwrap(episode.userData?.positionTicks)
        XCTAssertEqual(bookmark, 650_000_000)
        var request = try playback(episode, account: viewer, resumeTicks: bookmark)
        request.maxStreamingBitrate = 4_000_000
        let file = try XCTUnwrap(episode.mediaSources?.first?.plexDirectEpisodeFile)
        request.plexDirectEpisodeFile = file
        var queue = PlaybackQueue(request: try playback(originalEpisode(), account: viewer))
        XCTAssertTrue(queue.replaceSeason(with: [request], startingAt: 0, requiringCappedPlexFile: file,
                                          carryingPlexTracks: .init(subtitle: .track(identity))))
        let player = NativePlayerSession(request: queue.current)
        defer { player.stop() }
        player.player.appliesMediaSelectionCriteriaAutomatically = true
        await player.start()
        try await wait("The named capped SRT did not render at the authorized source bookmark.") {
            player.navigationPosition > 66 && player.subtitleText == cue
        }
        let item = try XCTUnwrap(player.player.currentItem)
        let group = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let legible = try XCTUnwrap(group)
        XCTAssertFalse(legible.options.isEmpty)
        XCTAssertFalse(player.player.appliesMediaSelectionCriteriaAutomatically)
        XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: legible))
        XCTAssertNil(player.selectedEmbeddedSubtitle)
        let events = try await stockAudioReceipt(at: address).events
        XCTAssertEqual(events.first { $0.event == "playing" && $0.item == destination.id }?.time, "65000")
        XCTAssertEqual(events.filter { $0.event == "caption" }.map(\.item), [chosen.route])
        XCTAssertFalse(events.contains { $0.event == "preference-write" || $0.event == "unexpected-preference-write" })
        await player.stopAndWaitForReporting()
        XCTAssertTrue(player.player.appliesMediaSelectionCriteriaAutomatically)
    }

    #if os(iOS)
    func testStockPlexCappedAudioReplacementRetainsAnAlreadySelectedNamedSRT() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_NAMED_SRT_URL")
        let stock = try await stockAudioReceipt(at: address)
        let original = try XCTUnwrap(stock.episodes.first)
        let chosen = try XCTUnwrap(original.alternates?.first { !$0.forced })
        let chosenCue = try XCTUnwrap(chosen.cue)
        let resume = Int64(try XCTUnwrap(original.bookmark)) * 10_000
        let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
        let page = try await MediaServer(session: viewer).page(.detail(original.id))
        var request = try playback(XCTUnwrap(page.items.first), account: viewer, resumeTicks: resume)
        request.maxStreamingBitrate = 4_000_000
        let player = NativePlayerSession(request: request)
        defer { player.stop() }
        player.player.appliesMediaSelectionCriteriaAutomatically = true
        await player.start()
        try await wait("The capped episode did not deliver its saved cue at the bookmark.") {
            player.navigationPosition > Double(resume) / 10_000_000 && player.subtitleText == original.cue
        }

        let track = try XCTUnwrap(player.externalSubtitleTracks.first { $0.plexSource?.path == chosen.route })
        player.selectExternalSubtitle(track.id, explicitly: true)
        try await wait("The original full sidecar should render before changing audio.") { player.subtitleText == chosenCue }
        let originalItem = try XCTUnwrap(player.player.currentItem)
        let position = player.navigationPosition
        let before = try XCTUnwrap(player.selectedCappedPlexAudio)
        let alternate = try XCTUnwrap(player.cappedPlexAudioChoices.first { $0.id != before })
        await player.switchCappedPlexAudio(alternate.id)
        try await wait("The replacement encoder must retain the already selected full sidecar.") {
            player.player.currentItem !== originalItem && player.subtitleText == chosenCue && player.selectedEmbeddedSubtitle == nil
        }
        XCTAssertEqual(player.selectedCappedPlexAudio, alternate.id)
        XCTAssertEqual(player.navigationPosition, position, accuracy: 2)
        let replacement = try XCTUnwrap(player.player.currentItem)
        if let group = try await replacement.asset.loadMediaSelectionGroup(for: .legible) {
            XCTAssertNil(replacement.currentMediaSelection.selectedMediaOption(in: group))
        }
        XCTAssertNil(player.selectedEmbeddedSubtitle)
        XCTAssertFalse(player.player.appliesMediaSelectionCriteriaAutomatically)
        let events = try await stockAudioReceipt(at: address).events
        XCTAssertEqual(events.filter { $0.event == "caption" && $0.item == chosen.route }.count, 2)
        XCTAssertEqual(events.filter { $0.event == "preference-write" }.map(\.item), [original.part])
        XCTAssertFalse(events.contains { $0.event == "unexpected-preference-write" })
        for barrier in ["fixture/next-up-release-stop", "fixture/next-up-release-encoder"] {
            var release = URLRequest(url: address.appending(path: barrier))
            release.httpMethod = "POST"
            PlexLinkClient.configure(&release, deviceID: viewer.deviceID, token: viewer.token)
            let (_, receipt) = try await URLSession.shared.data(for: release)
            XCTAssertEqual((receipt as? HTTPURLResponse)?.statusCode, 204)
        }
        await player.stopAndWaitForReporting()
        XCTAssertTrue(player.player.appliesMediaSelectionCriteriaAutomatically)
    }
    #endif

    #if os(iOS)
    func testStockPlexCappedEmbeddedSelectionKeepsTheExactEpisodeAndSourceClock() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_CAPPED_NEXT_UP_EMBEDDED_URL")
        let receipt = try await stockAudioReceipt(at: address)
        let source = try XCTUnwrap(receipt.episodes.first)
        let chosen = try XCTUnwrap(source.embedded?.fullIDs.first)
        let resume = Int64(try XCTUnwrap(source.bookmark)) * 10_000
        let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
        let page = try await MediaServer(session: viewer).page(.detail(source.id))
        var request = try playback(XCTUnwrap(page.items.first), account: viewer, resumeTicks: resume)
        request.maxStreamingBitrate = 4_000_000
        let player = NativePlayerSession(request: request)
        defer { player.stop() }
        await player.start()
        try await wait("The exact capped file should play its saved SRT at the original bookmark.") {
            player.navigationPosition > Double(resume) / 10_000_000 && player.subtitleText == source.cue
        }
        let confirmedFile = try XCTUnwrap(player.verifiedPlexNextUpFile)
        let logicalSession = try XCTUnwrap(player.resolvedPlaySessionID)
        let originalAudio = try XCTUnwrap(player.selectedCappedPlexAudio)
        let originalItem = try XCTUnwrap(player.player.currentItem)

        let position = player.navigationPosition
        try await player.switchBurnedSubtitle(chosen)
        try await wait("Plex should replace the native item with the selected server-rendered caption.") {
            player.player.currentItem !== originalItem && player.selectedBurnedSubtitleID == chosen
        }
        XCTAssertEqual(player.verifiedPlexNextUpFile, confirmedFile)
        XCTAssertEqual(player.resolvedPlaySessionID, logicalSession)
        XCTAssertEqual(player.selectedCappedPlexAudio, originalAudio)
        XCTAssertEqual(player.navigationPosition, position, accuracy: 2)
        XCTAssertNil(player.selectedExternalSubtitle)
        let events = try await stockAudioReceipt(at: address).events
        let preference = try XCTUnwrap(events.firstIndex { $0.event == "caption-preference-write" && $0.item == source.part })
        let readback = try XCTUnwrap(events.firstIndex { $0.event == "caption-preference-readback" && $0.item == source.id })
        let rendered = try XCTUnwrap(events.firstIndex { $0.event == "encoder-caption-confirmed" && $0.item == source.id
            && $0.time == "burn:\(chosen)" })
        XCTAssertLessThan(preference, readback)
        XCTAssertLessThan(readback, rendered)
        XCTAssertEqual(events.filter { $0.event == "caption-preference-write" }.map(\.time), [String(chosen)])
        XCTAssertFalse(events.contains { $0.event == "preference-write" || $0.event == "unexpected-preference-write" })

        for path in ["fixture/next-up-release-stop", "fixture/next-up-release-encoder"] {
            var release = URLRequest(url: address.appending(path: path))
            release.httpMethod = "POST"
            PlexLinkClient.configure(&release, deviceID: viewer.deviceID, token: viewer.token)
            let (_, accepted) = try await URLSession.shared.data(for: release)
            XCTAssertEqual((accepted as? HTTPURLResponse)?.statusCode, 204)
        }
        await player.stopAndWaitForReporting()
    }
    #endif

    func testStockPlexNextUpKeepsPrimarySubtitlesOffAndDecodesTheChosenAudio() async throws {
        try await verifyStockNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_SUBTITLE_OFF_URL", selectsJapanese: true,
                                       expectedLanguage: "ja", expectedMatchingTracks: 1, selectsPrimaryOff: true)
    }

    func testStockPlexNextUpKeepsPrimarySubtitlesOffWithoutChangingSavedAudio() async throws {
        try await verifyStockNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_SUBTITLE_OFF_URL", selectsJapanese: false,
                                       expectedLanguage: "en", expectedMatchingTracks: 1, selectsPrimaryOff: true)
    }

    func testStockPlexNextUpDeliversTheChosenSRTAndDecodesTheChosenAudio() async throws {
        try await verifyStockNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_SRT_URL", selectsJapanese: true,
                                       expectedLanguage: "ja", expectedMatchingTracks: 1, namedCaption: .chosen)
    }

    func testStockPlexNextUpRestoresTheSavedSRTWhenTheChosenSidecarFails() async throws {
        try await verifyStockNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_UNAVAILABLE_SRT_URL", selectsJapanese: true,
                                       expectedLanguage: "ja", expectedMatchingTracks: 1, namedCaption: .unavailable)
    }

    func testStockPlexNextUpRendersTheFreshNamedEmbeddedCaption() async throws {
        try await verifyStockNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_EMBEDDED_URL", selectsJapanese: true,
                                       expectedLanguage: "ja", expectedMatchingTracks: 1, embeddedCaption: .chosen)
    }

    func testStockPlexNextUpRendersSavedEmbeddedCaptionForAmbiguousFullTracks() async throws {
        try await verifyStockNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_AMBIGUOUS_EMBEDDED_URL", selectsJapanese: true,
                                       expectedLanguage: "ja", expectedMatchingTracks: 1, embeddedCaption: .ambiguous)
    }

    func testStockPlexNextUpRendersSavedEmbeddedCaptionInsteadOfTheForcedOnlyMatch() async throws {
        try await verifyStockNextUpAudio(fixture: "MOONFIN_STOCK_PLEX_NEXT_UP_FORCED_EMBEDDED_URL", selectsJapanese: true,
                                       expectedLanguage: "ja", expectedMatchingTracks: 1, embeddedCaption: .forcedOnly)
    }

    private func verifyStockNextUpAudio(fixture name: String, selectsJapanese: Bool,
                                       expectedLanguage: String, expectedMatchingTracks: Int, selectsPrimaryOff: Bool = false,
                                       namedCaption: CaptionCarry? = nil, embeddedCaption: EmbeddedCarry? = nil) async throws {
        let address = try fixture(name)
        let initial = try await stockAudioReceipt(at: address)
        let from = try XCTUnwrap(initial.episodes.first)
        let to = try XCTUnwrap(initial.episodes.dropFirst().first)
        let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
        let catalog = MediaServer(session: viewer)
        let originalPage = try await catalog.page(.detail(from.id))
        let successorPage = try await catalog.page(.detail(to.id))
        let originalEpisode = try XCTUnwrap(originalPage.items.first)
        let successor = try XCTUnwrap(successorPage.items.first)
        let bookmark = try XCTUnwrap(originalEpisode.userData?.positionTicks)
        let expectedBookmark: Int64 = embeddedCaption == nil ? 700_000_000 : 620_000_000
        XCTAssertEqual(bookmark, expectedBookmark)
        let originalRendition = embeddedCaption == nil ? nil : try verifyStockEmbeddedRendition(originalEpisode, expected: from)
        let successorRendition = embeddedCaption == nil ? nil : try verifyStockEmbeddedRendition(successor, expected: to)
        let oldRequest = try playback(originalEpisode, account: viewer, resumeTicks: bookmark, rendition: originalRendition)
        var nextRequest = try playback(successor, account: viewer, rendition: successorRendition)
        nextRequest.plexDirectEpisodeFile = try XCTUnwrap(successor.mediaSources?.first?.plexDirectEpisodeFile)
        var queue = PlaybackQueue(request: oldRequest)
        queue.append([nextRequest])
        let original = NativePlayerSession(request: oldRequest, observesNextUp: true)
        if embeddedCaption != nil { preferStockEmbeddedEnglish(in: original) }
        defer { original.stop() }
        await original.start()
        try await wait("The original authorized Direct Play episode never resumed at its stock bookmark.") {
            original.navigationPosition > Double(expectedBookmark) / 10_000_000 && audioLanguage(in: original) == "en"
        }
        let japanese = try XCTUnwrap(original.audioTracks.first { $0.episodeIdentity?.language == "ja" })
        let originalIndex = try XCTUnwrap(original.audioTracks.firstIndex { $0.id == japanese.id })
        if selectsJapanese {
            original.selectAudioTrack(japanese.id)
            XCTAssertEqual(audioLanguage(in: original), "ja")
        }
        var explicitSubtitle: PlaybackEpisodeTrackSelection.Subtitle?
        if selectsPrimaryOff || namedCaption != nil {
            let authoredCue = try XCTUnwrap(from.cue)
            try await wait("The original stock file must render its saved English sidecar.") {
                original.subtitleText == authoredCue
            }
            XCTAssertNotNil(original.selectedExternalSubtitle)
        }
        if selectsPrimaryOff {
            original.selectEmbeddedSubtitle(nil)
            explicitSubtitle = .off
            XCTAssertNil(original.subtitleText)
        } else if namedCaption != nil {
            let chosen = try XCTUnwrap(from.alternates?.first { !$0.forced })
            let local = try XCTUnwrap(original.externalSubtitleTracks.first { $0.plexSource?.path == chosen.route })
            let cue = try XCTUnwrap(chosen.cue)
            original.selectExternalSubtitle(local.id, explicitly: true)
            try await wait("The original file did not render its chosen full SRT.") { original.subtitleText == cue }
            explicitSubtitle = .track(try XCTUnwrap(local.episodeIdentity))
        } else if embeddedCaption != nil {
            let metadata = try XCTUnwrap(from.embedded)
            let meter = try await observeStockEmbeddedCaptions(in: original)
            let english = try XCTUnwrap(original.embeddedSubtitleTracks.first {
                $0.episodeIdentity?.language == "en" && $0.episodeIdentity?.isForced == false
            })
            original.selectEmbeddedSubtitle(english.id)
            await original.seekFromNavigation(to: 80.25)
            try await wait("The authorized file did not emit its saved full embedded English cue.") { meter.contains(metadata.defaultCue) }
            let french = try XCTUnwrap(original.embeddedSubtitleTracks.first {
                $0.episodeIdentity?.language == "fr" && $0.episodeIdentity?.isForced == false
            })
            original.selectEmbeddedSubtitle(french.id)
            explicitSubtitle = .plexEmbedded(try XCTUnwrap(french.episodeIdentity))
            await original.seekFromNavigation(to: 84.25)
            try await wait("The original chosen French track did not emit its authored embedded cue.") { meter.contains(metadata.chosenCue) }
        }
        XCTAssertEqual(original.episodeTrackSelection.subtitle, explicitSubtitle)
        original.player.pause()
        await original.seekFromNavigation(to: embeddedCaption == nil ? 95.25 : 179.25)
        try await wait("The original file did not reach the Next Up source window.") {
            PlaybackNextUpDisplay.extended.includes(original.nextUpWindow)
        }
        let oldFile = try XCTUnwrap(original.verifiedPlexNextUpFile)
        let nextFile = try XCTUnwrap(queue.matchingPlexNextUpFile(verifiedPlexFile: oldFile))
        XCTAssertEqual(String(oldFile.part.partID), from.part)
        XCTAssertEqual(String(nextFile.part.partID), to.part)
        XCTAssertTrue(original.finishFromNextUp(display: .extended))
        let report = try XCTUnwrap(original.finishedReport)
        let selection = report.tracks(matching: oldFile)
        XCTAssertEqual(selection?.audio, selectsJapanese ? japanese.episodeIdentity : nil)
        XCTAssertEqual(selection?.subtitle, explicitSubtitle)
        XCTAssertNil(report.tracks(matching: nextFile))
        XCTAssertTrue(queue.finish(playbackID: queue.playbackID))
        let offer = try XCTUnwrap(queue.nextUp)

        let deadline = ContinuousClock.now + .seconds(8)
        var waiting = try await stockAudioReceipt(at: address).events
        while !waiting.contains(where: { $0.event == "stop-requested" && $0.item == from.id }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(75))
            waiting = try await stockAudioReceipt(at: address).events
        }
        XCTAssertEqual(waiting.filter { $0.event == "stop-requested" && $0.item == from.id }.count, 1)
        XCTAssertFalse(waiting.contains { $0.event == "stopped" && $0.item == from.id })
        XCTAssertFalse(waiting.contains { $0.event == "part" && $0.item == to.part })
        XCTAssertEqual(queue.current.itemID, from.id)
        var release = URLRequest(url: address.appending(path: "fixture/next-up-release-stop"))
        release.httpMethod = "POST"
        release.setValue(viewer.deviceID, forHTTPHeaderField: "X-Plex-Client-Identifier")
        release.setValue(viewer.token, forHTTPHeaderField: "X-Plex-Token")
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        let permitted = await PlaybackAutomationSelection.permitsTransition(after: report.stop, requiresSuccessfulStop: true) { true }
        guard permitted else {
            XCTFail("The fresh episode requires a confirmed original Plex Stop.")
            return
        }
        XCTAssertTrue(queue.advance(offer, requiring: nextFile, carryingPlexTracks: selection))
        let next = NativePlayerSession(request: queue.current, episodeTrackSelection: queue.plexNextUpTracks)
        defer { next.stop() }
        await next.start()
        try await wait("The fresh Direct Play episode did not start with its actual track group.") {
            next.navigationPosition > 0.1 && next.audioTracks.count >= 3
        }
        XCTAssertEqual(audioLanguage(in: next), expectedLanguage)
        let embeddedMeter = embeddedCaption == nil ? nil : try await observeStockEmbeddedCaptions(in: next)
        var finalCaption: String?
        if let namedCaption {
            let chosen = try XCTUnwrap(to.alternates?.first { !$0.forced })
            let expectedCue = try XCTUnwrap(namedCaption == .chosen ? chosen.cue : to.cue)
            finalCaption = try XCTUnwrap(namedCaption == .chosen ? chosen.route : to.caption)
            try await wait("The fresh player did not render the expected full or fallback stock cue.") {
                next.subtitleText == expectedCue
            }
            XCTAssertEqual(next.externalSubtitleTracks.first { $0.id == next.selectedExternalSubtitle }?.plexSource?.path, finalCaption)
            XCTAssertEqual(next.episodeTrackSelection.subtitle, namedCaption == .chosen ? explicitSubtitle : nil)
        }
        XCTAssertEqual(next.audioTracks.filter { $0.episodeIdentity?.language == "ja" }.count, expectedMatchingTracks)
        if expectedLanguage == "ja" {
            XCTAssertNotEqual(next.audioTracks.firstIndex { $0.id == next.selectedAudioTrack }, originalIndex)
        }
        if #available(iOS 27, tvOS 27, *) {
            let item = try XCTUnwrap(next.player.currentItem)
            let meter = PlexEpisodeAudioMeter()
            try await meter.observe(item, language: expectedLanguage)
            var live: [Double] = []
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(175))
                if meter.frequency > 0 { live.append(meter.frequency) }
            }
            item.audioMix = nil
            let decoded = try await PlexEpisodeAudioMeter().decodeSelectedPart(of: item, language: expectedLanguage, time: 0.1)
            let expected = expectedLanguage == "ja" ? 990.0 : 490.0
            XCTAssertGreaterThanOrEqual(live.count, 5, "The fresh authorized player must deliver decoded audio.")
            if !live.isEmpty { XCTAssertEqual(live.sorted()[live.count / 2], expected, accuracy: 90) }
            XCTAssertEqual(decoded, expected, accuracy: 90)
            print("Stock Plex Next Up \(expectedLanguage) received live PCM estimates \(live) Hz. The exact file decodes at \(decoded) Hz.")
        }
        let final = try await stockAudioReceipt(at: address).events
        let stop = try XCTUnwrap(final.firstIndex { $0.event == "stopped" && $0.item == from.id })
        let firstFile = try XCTUnwrap(final.firstIndex { $0.event == "part" && $0.item == to.part })
        let successorStarts = final.filter { $0.event == "playing" && $0.item == to.id }
        XCTAssertEqual(final[stop].time, embeddedCaption == nil ? "96000" : "180000")
        XCTAssertEqual(successorStarts.first?.time, "0")
        XCTAssertEqual(Set(successorStarts.compactMap(\.session)).count, 1)
        XCTAssertNotEqual(successorStarts.first?.session, final[stop].session)
        XCTAssertEqual(final.filter { $0.event == "stopped" && $0.item == from.id }.count, 1)
        XCTAssertLessThan(stop, firstFile)
        if selectsPrimaryOff {
            XCTAssertNil(next.selectedExternalSubtitle)
            XCTAssertNil(next.selectedEmbeddedSubtitle)
            XCTAssertNil(next.subtitleText)
            XCTAssertEqual(next.episodeTrackSelection.subtitle, .off)
            let firstCaption = try XCTUnwrap(from.caption)
            XCTAssertEqual(Set(final.filter { $0.event == "caption" }.map(\.item)), [firstCaption])
        }
        if let namedCaption, let finalCaption {
            let originalDefault = try XCTUnwrap(from.caption)
            let originalChosen = try XCTUnwrap(from.alternates?.first { !$0.forced })
            let nextChosen = try XCTUnwrap(to.alternates?.first { !$0.forced })
            var expectedPaths = [originalDefault, originalChosen.route]
            if namedCaption == .unavailable { expectedPaths.append(nextChosen.route) }
            expectedPaths.append(finalCaption)
            XCTAssertEqual(final.filter { $0.event == "caption" }.map(\.item), expectedPaths)
            let firstSuccessorCaption = try XCTUnwrap(final.firstIndex { $0.event == "caption" && $0.item == nextChosen.route })
            XCTAssertLessThan(stop, firstSuccessorCaption)
        }
        if let embeddedCaption {
            let metadata = try XCTUnwrap(to.embedded)
            let meter = try XCTUnwrap(embeddedMeter)
            let selected = embeddedSelection(in: next)
            let cue = embeddedCaption == .chosen ? metadata.chosenCue : metadata.defaultCue
            let deadline = ContinuousClock.now + .seconds(5)
            while !meter.contains(cue), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(meter.contains(cue), "Expected authored full cue \(cue), got \(meter.cues). Native selection \(String(describing: selected)).")
            XCTAssertEqual(selected?.language, embeddedCaption == .chosen ? "fr" : "en")
            XCTAssertEqual(selected?.isForced, false)
            XCTAssertFalse(next.player.appliesMediaSelectionCriteriaAutomatically)
            XCTAssertEqual(next.episodeTrackSelection.subtitle, embeddedCaption == .chosen ? explicitSubtitle : nil)
            XCTAssertFalse(final.contains { $0.event == "caption" })
            XCTAssertEqual(try XCTUnwrap(final.first { $0.event == "playing" && $0.item == from.id }?.time), "62000")
            if embeddedCaption == .ambiguous { XCTAssertEqual(metadata.fullIDs.count, 2) }
            if embeddedCaption == .forcedOnly {
                XCTAssertTrue(metadata.fullIDs.isEmpty)
                XCTAssertEqual(metadata.forcedIDs?.count, 1)
            }
        }
        XCTAssertFalse(final.contains { $0.event == "preference-write" })
        await next.stopAndWaitForReporting()
        if embeddedCaption != nil { XCTAssertTrue(next.player.appliesMediaSelectionCriteriaAutomatically) }
    }

    private enum CaptionCarry { case chosen, ambiguous, unavailable }
    private enum EmbeddedCarry { case chosen, ambiguous, forcedOnly }

    private func verifyStockPlexEpisodeAudio(fixture name: String, destinationLanguage: String, destinationTracks: Int,
                                            carriesPrimaryOff: Bool = false, captionCarry: CaptionCarry? = nil,
                                            embeddedCarry: EmbeddedCarry? = nil) async throws {
        let address = try fixture(name)
        let initial = try await stockAudioReceipt(at: address)
        XCTAssertEqual(initial.episodes.count, 2)
        let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
        let catalog = MediaServer(session: viewer)
        let from = initial.episodes[0]
        let to = initial.episodes[1]
        let initialDetails = try await catalog.page(.detail(from.id))
        let oldEpisode = try XCTUnwrap(initialDetails.items.first)
        let originalRendition = embeddedCarry == nil ? nil : try verifyStockEmbeddedRendition(oldEpisode, expected: from)
        let oldRequest = try playback(oldEpisode, account: viewer, rendition: originalRendition)
        let original = NativePlayerSession(request: oldRequest)
        let originalAutomaticPolicy = original.player.appliesMediaSelectionCriteriaAutomatically
        if embeddedCarry != nil { preferStockEmbeddedEnglish(in: original) }
        defer { original.stop() }
        await original.start()
        try await wait("The original English Direct Play did not start.") {
            original.navigationPosition > 0.1 && audioLanguage(in: original) == "en"
        }
        let japanese = try XCTUnwrap(original.audioTracks.first { $0.episodeIdentity?.language == "ja" })
        let originalIndex = try XCTUnwrap(original.audioTracks.firstIndex { $0.id == japanese.id })
        if carriesPrimaryOff {
            let cue = try XCTUnwrap(from.cue)
            try await wait("The original file never rendered its active stock SRT before Off.") { original.subtitleText == cue }
            let primary = try XCTUnwrap(original.selectedExternalSubtitle)
            original.selectEmbeddedSubtitle(nil)
            XCTAssertEqual(original.episodeTrackSelection, PlaybackEpisodeTrackSelection(subtitle: .off))
            original.selectExternalSubtitle(primary, explicitly: true)
            try await wait("The original file did not re-enable the selected stock SRT.") { original.subtitleText == cue }
            let identity = try XCTUnwrap(original.externalSubtitleTracks.first { $0.id == primary }?.episodeIdentity)
            XCTAssertEqual(identity.language, "en")
            XCTAssertEqual(original.episodeTrackSelection.subtitle, .track(identity))
            original.selectEmbeddedSubtitle(nil)
            XCTAssertNil(original.selectedExternalSubtitle)
            XCTAssertNil(original.subtitleText)
        }
        if captionCarry != nil {
            let defaultCue = try XCTUnwrap(from.cue)
            try await wait("The original file did not render its stock English SRT before selection.") { original.subtitleText == defaultCue }
            let alternate = try XCTUnwrap(from.alternates?.first { !$0.forced })
            let chosen = try XCTUnwrap(original.externalSubtitleTracks.first { $0.plexSource?.path == alternate.route })
            let chosenCue = try XCTUnwrap(alternate.cue)
            original.selectExternalSubtitle(chosen.id, explicitly: true)
            try await wait("The original file did not render the chosen Japanese SRT.") { original.subtitleText == chosenCue }
            let identity = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: alternate.title))
            XCTAssertEqual(original.episodeTrackSelection.subtitle, .track(identity))
        }
        original.selectAudioTrack(japanese.id)
        XCTAssertEqual(audioLanguage(in: original), "ja")
        if embeddedCarry != nil {
            try await wait("The original file did not expose its native subtitle options.") { !original.embeddedSubtitleTracks.isEmpty }
            let french = try XCTUnwrap(original.embeddedSubtitleTracks.first {
                $0.episodeIdentity?.language == "fr" && $0.episodeIdentity?.isForced == false
            })
            original.selectEmbeddedSubtitle(french.id)
            XCTAssertEqual(embeddedSelection(in: original)?.language, "fr")
            XCTAssertEqual(embeddedSelection(in: original)?.isForced, false)
            let identity = try XCTUnwrap(french.episodeIdentity)
            XCTAssertEqual(original.episodeTrackSelection.subtitle, .plexEmbedded(identity))
            XCTAssertFalse(original.player.appliesMediaSelectionCriteriaAutomatically)
        }

        let scope = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: oldRequest, session: viewer))
        let browser = PlaybackEpisodeBrowser(request: scope, policy: KidsModePolicy(enabled: false), isCurrent: { true })
        browser.open(scope, policy: KidsModePolicy(enabled: false))
        defer { browser.close() }
        try await wait("The authorized stock Plex season list did not load.") {
            browser.seasons.contains { $0.id == to.season }
        }
        browser.selectSeason(to.season)
        try await wait("The authorized destination episode did not load.") {
            browser.episodes?.contains { $0.id == to.id } == true
        }
        let selection = try await browser.confirmEpisode(to.id)
        let incoming = selection.episodes[selection.index]
        let destinationRendition = embeddedCarry == nil ? nil : try verifyStockEmbeddedRendition(incoming, expected: to)
        let newRequest = try playback(incoming, account: viewer, resumeTicks: incoming.userData?.positionTicks ?? 0,
                                      rendition: destinationRendition)
        let carried = scope.permitsTrackCarry(to: newRequest) ? original.episodeTrackSelection : nil
        XCTAssertEqual(carried?.audio, japanese.episodeIdentity)
        if carriesPrimaryOff { XCTAssertEqual(carried?.subtitle, .off) }
        let stoppedID = try XCTUnwrap(original.resolvedPlaySessionID)
        await original.stopAndWaitForReporting()
        if embeddedCarry != nil { XCTAssertEqual(original.player.appliesMediaSelectionCriteriaAutomatically, originalAutomaticPolicy) }

        let next = NativePlayerSession(request: newRequest, episodeTrackSelection: carried)
        let nextAutomaticPolicy = next.player.appliesMediaSelectionCriteriaAutomatically
        if embeddedCarry != nil { preferStockEmbeddedEnglish(in: next) }
        defer { next.stop() }
        await next.start()
        try await wait("The fresh stock Plex file did not play from its original bookmark.") {
            next.navigationPosition > 65.1 && next.audioTracks.count == destinationTracks
        }
        if captionCarry != nil {
            try await wait("The new file did not render either its chosen SRT or its stock default.") { next.subtitleText != nil }
        }
        let legibleMeter = embeddedCarry == nil ? nil : try await observeStockEmbeddedCaptions(in: next)
        let item = try XCTUnwrap(next.player.currentItem)
        let group = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let audio = try XCTUnwrap(group)
        let selectedLanguage = try XCTUnwrap(item.currentMediaSelection.selectedMediaOption(in: audio)?.extendedLanguageTag)
        XCTAssertEqual(selectedLanguage, destinationLanguage)
        XCTAssertEqual(audioLanguage(in: next), destinationLanguage)
        XCTAssertEqual(next.audioTracks.filter { $0.episodeIdentity?.language == "ja" }.count, destinationTracks == 4 ? 2 : 1)
        XCTAssertNotEqual(next.audioTracks.firstIndex { $0.id == next.selectedAudioTrack }, originalIndex)
        XCTAssertLessThan(next.navigationPosition, 70)
        if #available(iOS 27, tvOS 27, *) {
            let meter = PlexEpisodeAudioMeter()
            try await meter.observe(item, language: selectedLanguage)
            var live: [Double] = []
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(175))
                if meter.frequency > 0 { live.append(meter.frequency) }
            }
            item.audioMix = nil
            let decoded = try await PlexEpisodeAudioMeter().decodeSelectedPart(of: item, language: selectedLanguage, time: 65.1)
            print("Stock Plex successor live PCM estimates \(live) Hz at \(meter.rate) Hz. Selected file decodes at \(decoded) Hz with audible language \(selectedLanguage).")
            let expected = destinationLanguage == "ja" ? 990.0 : 490.0
            XCTAssertEqual(decoded, expected, accuracy: 90)
            XCTAssertGreaterThanOrEqual(live.count, 5, "The active stock player must deliver decoded audio.")
            if !live.isEmpty { XCTAssertEqual(live.sorted()[live.count / 2], expected, accuracy: 90) }
        }
        let newID = try XCTUnwrap(next.resolvedPlaySessionID)
        XCTAssertNotEqual(newID, stoppedID)

        let events = try await stockAudioReceipt(at: address).events
        let stop = try XCTUnwrap(events.firstIndex { $0.event == "stopped" && $0.item == from.id })
        let file = try XCTUnwrap(events.firstIndex { $0.event == "part" && $0.item == to.part })
        XCTAssertLessThan(stop, file)
        XCTAssertEqual(events[stop].session, stoppedID)
        XCTAssertEqual(events.filter { $0.event == "stopped" && $0.item == from.id }.count, 1)
        XCTAssertFalse(events.contains { $0.event == "preference-write" })
        if let embeddedCarry {
            let media = try XCTUnwrap(to.embedded)
            let meter = try XCTUnwrap(legibleMeter)
            XCTAssertEqual(events.first { $0.event == "playing" && $0.item == to.id }?.time, "65000")
            if embeddedCarry == .chosen {
                XCTAssertTrue(meter.contains(media.chosenCue), "Expected the replacement French cue, got \(meter.cues)")
                XCTAssertEqual(embeddedSelection(in: next)?.language, "fr")
                XCTAssertEqual(embeddedSelection(in: next)?.isForced, false)
                let identity = try XCTUnwrap(embeddedSelection(in: next))
                XCTAssertEqual(next.episodeTrackSelection.subtitle, .plexEmbedded(identity))
                XCTAssertFalse(next.player.appliesMediaSelectionCriteriaAutomatically)
            } else {
                XCTAssertFalse(meter.contains(media.chosenCue))
                XCTAssertEqual(embeddedSelection(in: next)?.language, "en")
                XCTAssertEqual(embeddedSelection(in: next)?.isForced, true)
                XCTAssertNil(next.episodeTrackSelection.subtitle)
                XCTAssertEqual(next.player.appliesMediaSelectionCriteriaAutomatically, nextAutomaticPolicy)
            }
            XCTAssertFalse(events.contains { $0.event == "caption" })
        }
        if carriesPrimaryOff {
            XCTAssertNil(next.selectedExternalSubtitle)
            XCTAssertNil(next.selectedEmbeddedSubtitle)
            XCTAssertNil(next.subtitleText)
            XCTAssertEqual(Set(events.filter { $0.event == "caption" }.map(\.item)), [try XCTUnwrap(from.caption)])
        }
        if let captionCarry {
            let originalChosen = try XCTUnwrap(from.alternates?.first { !$0.forced })
            let offered = try XCTUnwrap(to.alternates)
            XCTAssertEqual(offered.filter(\.forced).count, 1)
            XCTAssertEqual(offered.filter { !$0.forced }.count, captionCarry == .ambiguous ? 2 : 1)
            let requested = events.filter { $0.event == "caption" }.map(\.item)
            var expected = [try XCTUnwrap(from.caption), originalChosen.route]
            let finalRoute: String
            let finalCue: String
            if captionCarry == .chosen {
                let chosen = try XCTUnwrap(offered.first { !$0.forced })
                finalRoute = chosen.route
                finalCue = try XCTUnwrap(chosen.cue)
            } else {
                finalRoute = try XCTUnwrap(to.caption)
                finalCue = try XCTUnwrap(to.cue)
                if captionCarry == .unavailable { expected.append(try XCTUnwrap(offered.first { !$0.forced }).route) }
            }
            expected.append(finalRoute)
            XCTAssertEqual(requested, expected)
            XCTAssertEqual(next.subtitleText, finalCue)
            let active = next.externalSubtitleTracks.first { $0.id == next.selectedExternalSubtitle }
            XCTAssertEqual(active?.plexSource?.path, finalRoute)
            if captionCarry == .chosen {
                let identity = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: active?.title))
                XCTAssertEqual(next.episodeTrackSelection.subtitle, .track(identity))
            } else {
                XCTAssertNil(next.episodeTrackSelection.subtitle)
            }
            XCTAssertNil(next.subtitleError)
        }
        await next.stopAndWaitForReporting()
        if embeddedCarry != nil { XCTAssertEqual(next.player.appliesMediaSelectionCriteriaAutomatically, nextAutomaticPolicy) }
    }

    private func verifyStockEmbeddedRendition(_ item: MediaItem, expected: StockAudioReceipt.Episode) throws -> String {
        let rendition = try XCTUnwrap(expected.rendition)
        let media = try XCTUnwrap(expected.embedded)
        let source = try XCTUnwrap(item.mediaSources?.first)
        XCTAssertEqual(item.mediaSources?.map(\.id), [rendition])
        let captions = try XCTUnwrap(source.plexPreplayCaptions)
        XCTAssertEqual(String(captions.partID), expected.part)
        XCTAssertTrue(captions.choices.contains { $0.id == media.defaultID && $0.embeddedIdentity?.language == "en" })
        if media.fullIDs.count == 1 {
            XCTAssertTrue(captions.choices.contains { $0.id == media.fullIDs[0] && $0.embeddedIdentity?.language == "fr" })
        } else {
            XCTAssertFalse(captions.choices.contains { media.fullIDs.contains($0.id) })
        }
        return rendition
    }

    private func preferStockEmbeddedEnglish(in session: NativePlayerSession) {
        let criteria = AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: [])
        session.player.setMediaSelectionCriteria(criteria, forMediaCharacteristic: .legible)
    }

    private func observeStockEmbeddedCaptions(in session: NativePlayerSession,
                                              selectsStockDefault: Bool = false) async throws -> PlexEpisodeLegibleMeter {
        let item = try XCTUnwrap(session.player.currentItem)
        let group = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let legible = try XCTUnwrap(group)
        let labels = legible.options.map(\.displayName)
        let selected = item.currentMediaSelection.selectedMediaOption(in: legible)?.displayName
        print("Stock MOV_TEXT native options \(labels), default \(legible.defaultOption?.displayName ?? "none"), selected \(selected ?? "none").")
        let meter = PlexEpisodeLegibleMeter()
        meter.observe(item)
        if selectsStockDefault {
            // AVFoundation exposes a forced-only option alongside the actual saved full English track.
            let english = legible.options.filter { option in
                guard let tag = option.extendedLanguageTag ?? option.locale?.identifier else { return false }
                return Locale.Language(identifier: tag).languageCode?.identifier == "en"
                    && !option.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
            }
            XCTAssertEqual(english.count, 1)
            item.select(try XCTUnwrap(english.first), in: legible)
            print("Stock saved full option selected: \(item.currentMediaSelection.selectedMediaOption(in: legible)?.displayName ?? "none").")
        }
        return meter
    }

    private func embeddedSelection(in session: NativePlayerSession) -> PlaybackEpisodeTrackIdentity? {
        session.embeddedSubtitleTracks.first { $0.id == session.selectedEmbeddedSubtitle }?.episodeIdentity
    }

    private func audioLanguage(in session: NativePlayerSession) -> String? {
        session.audioTracks.first { $0.id == session.selectedAudioTrack }?.languageTag
            .flatMap { Locale.Language(identifier: $0).languageCode?.identifier }
    }

    private func profile(at url: URL, user: String = "viewer", token: String = "plex-episode-viewer-token",
                         device: String = "plex-episode-browser") -> ServerSession {
        ServerSession(baseURL: url, serverName: "Plex Episodes", kind: .plex, userID: user, userName: user,
                      token: token, deviceID: device)
    }

    private func originalEpisode() -> MediaItem {
        var item = MediaItem(id: "81", name: "First Signal", type: "Episode")
        item.seriesID = "70"
        item.seasonID = "71"
        return item
    }

    private func playback(_ item: MediaItem, account: ServerSession, resumeTicks: Int64 = 0,
                          rendition: String? = nil) throws -> PlaybackRequest {
        PlaybackRequest(title: item.name, itemID: item.id, serverURL: account.baseURL, userID: account.userID,
                        authorization: account.authorization, accessToken: account.token, usesJellyfinEDL: false,
                        resumeTicks: resumeTicks, mediaSourceID: rendition ?? item.preferredMediaSourceID, runtimeTicks: item.runtimeTicks,
                        isEpisode: true, deviceID: account.deviceID, serverKind: .plex, accountID: account.accountID,
                        episodeContext: try XCTUnwrap(PlaybackEpisodeContext(item: item)))
    }

    private func fixture(_ name: String) throws -> URL {
        guard let value = ProcessInfo.processInfo.environment[name], let url = URL(string: value), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run the disposable loopback Plex episode fixture.")
        }
        return url
    }

    private func wait(_ message: String, until condition: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(12)
        repeat {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(75))
        } while ContinuousClock.now < limit
        throw PlaybackFailure(message)
    }

    private func waitForTimeline(at address: URL, with predicate: (Receipt.Event) -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(8)
        repeat {
            if try await receipt(at: address).events.contains(where: predicate) { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < limit
        throw PlaybackFailure("Plex did not report the requested timeline event.")
    }

    private func receipt(at address: URL) async throws -> Receipt {
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/state"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(Receipt.self, from: data)
    }

    private func stockAudioReceipt(at address: URL) async throws -> StockAudioReceipt {
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/episode-audio"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(StockAudioReceipt.self, from: data)
    }

    private struct StockAudioReceipt: Decodable {
        struct Episode: Decodable {
            struct Caption: Decodable {
                let route: String
                let title: String
                let forced: Bool
                let cue: String?
            }

            let id: String
            let season: String
            let part: String
            let caption: String?
            let cue: String?
            let alternates: [Caption]?
            let rendition: String?
            let bookmark: Int?
            let embedded: Embedded?

            struct Embedded: Decodable {
                let defaultCue: String
                let chosenCue: String
                let defaultID: Int
                let fullIDs: [Int]
                let forcedIDs: [Int]?
            }
        }

        struct Event: Decodable {
            let event: String
            let item: String
            let session: String?
            let time: String?
        }

        let episodes: [Episode]
        let events: [Event]
    }

    private struct Receipt: Decodable {
        struct Event: Decodable {
            let kind: String
            let item: String?
            let session: String?
            let time: Int?
            let oldStopped: Bool?
        }
        let events: [Event]
    }
}

private final class PlexEpisodeLegibleMeter: NSObject, AVPlayerItemLegibleOutputPushDelegate, @unchecked Sendable {
    private let samples = Mutex<[String: Int]>([:])
    private let output = AVPlayerItemLegibleOutput()

    var cues: Set<String> { samples.withLock { Set($0.keys) } }

    func contains(_ text: String) -> Bool { count(text) > 0 }

    func count(_ text: String) -> Int { samples.withLock { $0[text, default: 0] } }

    func observe(_ item: AVPlayerItem) {
        output.setDelegate(self, queue: .main)
        item.add(output)
    }

    func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        samples.withLock { seen in
            for string in strings {
                let text = string.string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    seen[text, default: 0] += 1
                    if seen[text] == 1 { print("Rendered native stock cue at \(itemTime.seconds)s: \(text)") }
                }
            }
        }
    }
}

private final class PlexEpisodeAudioMeter: Sendable {
    private let sampleRate = Atomic<Int>(0)
    private let measuredFrequency = Atomic<Int>(0)

    var frequency: Double { Double(measuredFrequency.load(ordering: .relaxed)) }
    var rate: Int { sampleRate.load(ordering: .relaxed) }

    @MainActor
    @available(iOS 27, tvOS 27, *)
    func observe(_ item: AVPlayerItem, language: String) async throws {
        let track = try await audibleTrack(in: item.asset, language: language)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100,
                                         channels: 1, interleaved: false) else {
            throw PlaybackFailure("The stock episode test could not create its audio meter format.")
        }
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(self).toOpaque(),
            init: { _, context, storage in
                storage.pointee = Unmanaged<PlexEpisodeAudioMeter>.fromOpaque(context!).retain().toOpaque()
            },
            finalize: { tap in
                Unmanaged<PlexEpisodeAudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let meter = Unmanaged<PlexEpisodeAudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let description = format.pointee
                let isFloat = description.mFormatID == kAudioFormatLinearPCM
                    && description.mFormatFlags & kAudioFormatFlagIsFloat != 0 && description.mBitsPerChannel == 32
                meter.sampleRate.store(isFloat ? Int(description.mSampleRate) : 0, ordering: .relaxed)
            },
            unprepare: nil,
            process: { tap, frames, _, output, received, flags in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, output, flags, nil, received) == noErr else { return }
                let meter = Unmanaged<PlexEpisodeAudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                meter.measure(output.pointee.mBuffers, frames: received.pointee)
            }
        )
        var created: MTAudioProcessingTap?
        let result = MTAudioProcessingTapCreateWithPreferredFormat(kCFAllocatorDefault, &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects, format.formatDescription, &created)
        guard result == noErr, let created else {
            throw PlaybackFailure("The stock episode test could not tap AVPlayer's mixed audio (\(result)).")
        }
        let input = AVMutableAudioMixInputParameters(track: track)
        input.audioTapProcessor = created
        let mix = AVMutableAudioMix()
        mix.inputParameters = [input]
        item.audioMix = mix
    }

    @MainActor
    func decodeSelectedPart(of item: AVPlayerItem, language: String, time: Double) async throws -> Double {
        let streamed = try XCTUnwrap(item.asset as? AVURLAsset)
        let (download, response) = try await URLSession.shared.download(from: streamed.url)
        defer { try? FileManager.default.removeItem(at: download) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.host() == streamed.url.host(),
              response.url?.port == streamed.url.port, response.url?.path() == streamed.url.path() else {
            throw PlaybackFailure("The stock episode test could not read the exact Direct Play file.")
        }
        let original = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        try FileManager.default.moveItem(at: download, to: original)
        defer { try? FileManager.default.removeItem(at: original) }
        let asset = AVURLAsset(url: original)
        let track = try await audibleTrack(in: asset, language: language)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1
        ])
        guard reader.canAdd(output) else { throw PlaybackFailure("The selected stock audio could not be decoded.") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: time, preferredTimescale: 1_000),
                                       duration: CMTime(seconds: 0.5, preferredTimescale: 1_000))
        guard reader.startReading() else {
            throw reader.error ?? PlaybackFailure("Reading the selected stock audio failed.")
        }
        sampleRate.store(44_100, ordering: .relaxed)
        while frequency == 0, let samples = output.copyNextSampleBuffer() {
            try samples.withAudioBufferList { buffers, _ in
                if let buffer = buffers.first { measure(buffer, frames: samples.numSamples) }
            }
        }
        reader.cancelReading()
        XCTAssertGreaterThan(frequency, 0)
        return frequency
    }

    private func audibleTrack(in asset: AVAsset, language: String) async throws -> AVAssetTrack {
        let code = PlaybackEpisodeTrackIdentity(language: language, title: nil)?.language
        var options: [AVAssetTrack] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let tag = try await track.load(.extendedLanguageTag)
            let languageCode = try await track.load(.languageCode)
            let codeInFile = PlaybackEpisodeTrackIdentity(language: tag ?? languageCode, title: nil)?.language
            if code != nil && code == codeInFile { options.append(track) }
        }
        XCTAssertEqual(options.count, 1)
        return try XCTUnwrap(options.first)
    }

    private func measure(_ buffer: AudioBuffer, frames: Int) {
        let rate = sampleRate.load(ordering: .relaxed)
        let channels = Int(buffer.mNumberChannels)
        guard rate > 0, frames >= 512, channels > 0,
              Int(buffer.mDataByteSize) >= frames * channels * MemoryLayout<Float>.stride, let data = buffer.mData else { return }
        let samples = data.assumingMemoryBound(to: Float.self)
        var crossings = 0
        var previous = samples[0]
        var peak = abs(previous)
        for frame in 1..<frames {
            let current = samples[frame * channels]
            if previous <= 0 && current > 0 { crossings += 1 }
            peak = max(peak, abs(current))
            previous = current
        }
        guard peak > 0.025, crossings > 0 else { return }
        measuredFrequency.store(crossings * rate / (frames - 1), ordering: .relaxed)
    }
}
