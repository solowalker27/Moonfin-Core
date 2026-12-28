import AVFoundation
import XCTest
@testable import MoonfinNative

final class PlaybackNavigationTests: XCTestCase {
    func testMusicLibraryUsesTheAuthenticatedAncestorsRouteForJellyfinAndEmby() async throws {
        let body = Data("""
        [
          {"Id":"album","Type":"MusicAlbum","Name":"An Album"},
          {"Id":"library","Type":"CollectionFolder","CollectionType":"music","Name":"Record Collection"}
        ]
        """.utf8)
        for provider in [ServerKind.jellyfin, .emby] {
            let client = PlaybackNavigationClient(
                baseURL: URL(string: "https://media.example.test/proxy")!,
                authorization: "fixture-authorization", userID: "viewer", itemID: "track", sourceID: "track-edition",
                serverKind: provider, transport: { request in
                    let url = try XCTUnwrap(request.url)
                    XCTAssertEqual(url.path, "/proxy/Items/track/Ancestors")
                    XCTAssertEqual(request.httpMethod, "GET")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "fixture-authorization")
                    let userKey = provider == .emby ? "UserId" : "userId"
                    XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                                   [URLQueryItem(name: userKey, value: "viewer")])
                    XCTAssertLessThanOrEqual(request.timeoutInterval, 3)
                    return (body, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
                }
            )
            let known = await client.isInMusicLibrary()
            XCTAssertTrue(known)
        }
    }

    func testMusicLibraryDoesNotInferFromAlbumTagsInaccessibleOrConflictingLibraries() async throws {
        let cases = [
            (200, #"[]"#),
            (200, #"[{"Id":"album","Type":"MusicAlbum","Name":"Music","Artists":["Fixture"],"CollectionType":"music"}]"#),
            (200, #"[{"Id":"library","Type":"CollectionFolder","CollectionType":"books"}]"#),
            (200, #"[{"Id":"music","Type":"CollectionFolder","CollectionType":"music"},{"Id":"books","Type":"UserView","CollectionType":"books"}]"#),
            (403, #"[{"Id":"library","Type":"CollectionFolder","CollectionType":"music"}]"#),
            (200, #"[{"Id":"","Type":"CollectionFolder","CollectionType":"music"}]"#),
            (200, #"{"Type":"CollectionFolder","CollectionType":"music"}"#),
        ]
        for (status, raw) in cases {
            let client = PlaybackNavigationClient(
                baseURL: URL(string: "https://media.example.test")!, authorization: "fixture",
                userID: "viewer", itemID: "audio", sourceID: nil, serverKind: .jellyfin, transport: { request in
                    let url = try XCTUnwrap(request.url)
                    return (Data(raw.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
                }
            )
            let known = await client.isInMusicLibrary()
            XCTAssertFalse(known, raw)
        }
    }

    func testMusicLibrarySkipsUnsupportedProvidersAndMissingUserScope() async {
        for (kind, user) in [(ServerKind.plex, "viewer"), (.jellyfin, "")] {
            let client = PlaybackNavigationClient(
                baseURL: URL(string: "https://media.example.test")!, authorization: "fixture",
                userID: user, itemID: "audio", sourceID: nil, serverKind: kind, transport: { _ in
                    XCTFail("Called an unsupported or unscoped library endpoint")
                    throw MediaServerError.invalidResponse
                }
            )
            let known = await client.isInMusicLibrary()
            XCTAssertFalse(known)
        }
    }

    // test/data/utils/chapter_markers_test.dart
    func testChaptersFollowTheResolvedVersionAndValidateTimelinePositions() throws {
        let data = Data("""
        {"Chapters":[{"Name":"Default","StartPositionTicks":0}],
         "MediaSources":[
           {"Id":"4K","Chapters":[{"Name":"4K start","StartPositionTicks":0}]},
           {"Id":"HD","Chapters":[{"Name":"Middle","StartPositionTicks":600000000},
                {"Name":"Start","StartPositionTicks":0},
                {"Name":"Duplicate","StartPositionTicks":600000000},
                {"Name":"At end","StartPositionTicks":1200000000},
                {"StartPositionTicks":-100},
                {"Name":"Broken","StartPositionTicks":"broken"}]}
         ]}
        """.utf8)

        let selected = try PlaybackNavigationMetadata.decodeItem(data, sourceID: "hd", runtime: 120)
        XCTAssertEqual(selected.chapters.map(\.title), ["Start", "Middle"])
        XCTAssertEqual(selected.chapters.map(\.start), [0, 60])
        let fallback = try PlaybackNavigationMetadata.decodeItem(data, sourceID: "missing", runtime: 120)
        XCTAssertEqual(fallback.chapters.map(\.title), ["Default"])
    }

    // test/playback/chapter_steps_test.dart
    func testChapterStepsUseTheOriginalThreeSecondRestartGrace() {
        let chapters = [
            PlaybackChapter(title: "First", start: 0),
            PlaybackChapter(title: "Second", start: 300),
            PlaybackChapter(title: "Third", start: 600)
        ]
        let navigation = PlaybackNavigationMetadata(chapters: chapters)
        XCTAssertEqual(navigation.nextChapter(after: 120)?.start, 300)
        XCTAssertNil(navigation.nextChapter(after: 600))
        XCTAssertEqual(navigation.previousChapter(at: 420)?.start, 300)
        XCTAssertEqual(navigation.previousChapter(at: 302)?.start, 0)
        XCTAssertEqual(navigation.previousChapter(at: 303)?.start, 300)
        XCTAssertNil(navigation.previousChapter(at: 0))
    }

    // test/data/models/trickplay_info_test.dart
    func testSpritesChooseTheContainingTileAndClampToLastThumbnail() throws {
        let data = Data("""
        {"Trickplay":{"version":{"100":{"Width":100,"Height":60,"TileWidth":5,"TileHeight":4,
            "Interval":10000,"ThumbnailCount":22}}}}
        """.utf8)
        let navigation = try PlaybackNavigationMetadata.decodeItem(data, sourceID: "version", runtime: nil)
        let firstSheet = try XCTUnwrap(navigation.preview(at: 70))
        XCTAssertEqual(firstSheet.image, .sprite(width: 100, index: 0))
        XCTAssertEqual(firstSheet.sourceRect, CGRect(x: 200, y: 60, width: 100, height: 60))
        let rollover = try XCTUnwrap(navigation.preview(at: 200))
        XCTAssertEqual(rollover.image, .sprite(width: 100, index: 1))
        XCTAssertEqual(rollover.sourceRect, CGRect(x: 0, y: 0, width: 100, height: 60))
        let clamped = try XCTUnwrap(navigation.preview(at: 300))
        XCTAssertEqual(clamped.image, .sprite(width: 100, index: 1))
        XCTAssertEqual(clamped.sourceRect, CGRect(x: 100, y: 0, width: 100, height: 60))
        XCTAssertNil(navigation.preview(at: .infinity))
    }

    func testRequestedEditionNeverShowsAnotherEditionsPreview() throws {
        let data = Data("""
        {"Trickplay":{"4K":{"200":{"Width":200,"Height":100,"TileWidth":2,"TileHeight":2,"Interval":1000}},
                      "HD":{"320":{"Width":320,"Height":180,"TileWidth":0,"TileHeight":2,"Interval":1000}}}}
        """.utf8)
        let navigation = try PlaybackNavigationMetadata.decodeItem(data, sourceID: "HD", runtime: nil)
        XCTAssertNil(navigation.preview(at: 1.5))
    }

    // packages/server_emby/test/emby_trickplay_api_test.dart
    func testEmbyFramesStayOnTheirTimestampsAndUseTheAuthenticatedRoute() async throws {
        let base = try XCTUnwrap(URL(string: "https://emby.example.net/proxy/emby"))
        let client = PlaybackNavigationClient(
            baseURL: base, authorization: "MediaBrowser Token=\"fixture\"", userID: "viewer",
            itemID: "film", sourceID: "edit", serverKind: .emby,
            transport: { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "MediaBrowser Token=\"fixture\"")
                let status: Int
                let data: Data
                if url.path.hasSuffix("/ThumbnailSet") {
                    XCTAssertEqual(url.path, "/proxy/emby/Items/film/ThumbnailSet")
                    XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, [
                        URLQueryItem(name: "Width", value: "320"), URLQueryItem(name: "MediaSourceId", value: "edit")
                    ])
                    status = 200
                    data = Data("""
                    {"AspectRatio":1.777,"Thumbnails":[{"PositionTicks":75000000,"ImageTag":"old"},
                    {"PositionTicks":0,"ImageTag":"start"},{"PositionTicks":75000000,"ImageTag":"new+tag"},
                    {"PositionTicks":210000000,"ImageTag":"end"},{"PositionTicks":10,"ImageTag":" "},
                    {"PositionTicks":"bad","ImageTag":"ignored"}]}
                    """.utf8)
                } else {
                    XCTAssertEqual(url.path, "/proxy/emby/Users/viewer/Items/film")
                    status = 404
                    data = Data()
                }
                return (data, try XCTUnwrap(HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil, headerFields: nil
                )))
            }
        )
        let metadata = await client.load(runtime: nil, includePreviews: true)
        XCTAssertEqual(metadata.preview(at: 7.499)?.image, .frame(width: 320, ticks: 0, tag: "start"))
        let frame = try XCTUnwrap(metadata.preview(at: 7.5))
        XCTAssertEqual(frame.image, .frame(width: 320, ticks: 75_000_000, tag: "new+tag"))
        let imageRequest = try XCTUnwrap(client.previewRequest(frame.image))
        XCTAssertEqual(imageRequest.url?.path, "/proxy/emby/Items/film/Images/Thumbnail")
        let query = URLComponents(url: try XCTUnwrap(imageRequest.url), resolvingAgainstBaseURL: false)
        XCTAssertTrue(query?.percentEncodedQuery?.contains("tag=new%2Btag") == true)
        XCTAssertTrue(query?.queryItems?.contains(URLQueryItem(name: "PositionTicks", value: "75000000")) == true)
        XCTAssertEqual(imageRequest.value(forHTTPHeaderField: "Authorization"), "MediaBrowser Token=\"fixture\"")
    }

    func testNavigationSeekHonorsAnEditOnTheOriginalAVPlayerTimeline() async throws {
        let bundle = Bundle(for: Self.self)
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4")
            ?? bundle.url(forResource: "Demo", withExtension: "mp4"))
        let request = PlaybackRequest(
            title: "Demo", itemID: "demo", serverURL: nil, userID: "", authorization: "", accessToken: "",
            usesJellyfinEDL: false, runtimeTicks: 160_000_000, localURL: media
        )
        let session = await NativePlayerSession(request: request, editLoader: { _, _ in
            try EdlPlaybackPolicy.parse("5 7 0")
        })
        await session.start()
        await session.seekFromNavigation(to: 5.5)
        let position = await session.navigationPosition
        await session.stop()
        XCTAssertGreaterThanOrEqual(position, 6.95)
        XCTAssertLessThan(position, 8)
        let clock = VideoPlaybackTimeClock(position: position.rounded(), duration: 16, rate: 1, now: Date(),
                                           locale: Locale(identifier: "en_GB"))
        XCTAssertEqual(clock.label(for: .elapsed), .text("0:07"))
        XCTAssertEqual(clock.label(for: .timeRemaining), .text("-0:09"))
    }

    // test/util/playback_time_label_test.dart and PlaybackTimeLayout defaults.
    func testVideoTimeSlotsPreserveFlutterDefaultsAndFormatEveryValue() {
        let layout = VideoPlaybackTimeLayout()
        XCTAssertFalse(layout.isEnabled)
        XCTAssertEqual([layout[.aboveLeft], layout[.aboveCenter], layout[.aboveRight]], [.none, .none, .endsAt])
        XCTAssertEqual([layout[.belowLeft], layout[.belowCenter], layout[.belowRight]], [.elapsed, .none, .totalDuration])

        let now = Date(timeIntervalSince1970: 84_600)
        let timeZone = TimeZone(secondsFromGMT: 0)!
        let clock = VideoPlaybackTimeClock(position: 2_530, duration: 7_113, rate: 2, now: now,
                                           locale: Locale(identifier: "en_GB"), timeZone: timeZone)
        XCTAssertNil(clock.label(for: .none))
        XCTAssertEqual(clock.label(for: .elapsed), .text("42:10"))
        XCTAssertEqual(clock.label(for: .totalDuration), .text("1:58:33"))
        XCTAssertEqual(clock.label(for: .timeRemaining), .text("-1:16:23"))
        XCTAssertEqual(clock.label(for: .endsAt), .endsAt("00:08"))
        XCTAssertEqual(clock.label(for: .time), .text("23:30"))

        let localClock = VideoPlaybackTimeClock(position: 2_530, duration: 7_113, rate: 1, now: now,
                                                locale: Locale(identifier: "en_US"), timeZone: timeZone)
        guard case .text(let wallTime) = localClock.label(for: .time),
              case .endsAt(let endTime) = localClock.label(for: .endsAt) else {
            return XCTFail("Expected the wall clock and estimated end labels")
        }
        XCTAssertEqual(wallTime.split(whereSeparator: \.isWhitespace).joined(separator: " "), "11:30 PM")
        XCTAssertEqual(endTime.split(whereSeparator: \.isWhitespace).joined(separator: " "), "12:46 AM")
    }

    func testIPhoneOptionalButtonsPersistIndependentlyForEachViewer() throws {
        let supplied = Data(#"{"first":"zoom,speed,pending"}"#.utf8)
        var preferences = IPhonePlayerButtonPreferences(data: supplied)
        XCTAssertFalse(preferences.isShown(.speed, for: "first"))
        XCTAssertTrue(preferences.isShown(.info, for: "first"))
        XCTAssertTrue(preferences.isShown(.quality, for: "first"))
        preferences.setShown(false, for: .quality, accountID: "first")
        preferences.setShown(false, for: .info, accountID: "first")
        preferences.setShown(false, for: .info, accountID: "first")
        preferences.setShown(false, for: .speed, accountID: "second")
        preferences.setShown(false, for: .info, accountID: "")
        let reopened = IPhonePlayerButtonPreferences(data: preferences.data)
        XCTAssertFalse(reopened.isShown(.info, for: "first"))
        XCTAssertFalse(reopened.isShown(.speed, for: "first"))
        XCTAssertFalse(reopened.isShown(.speed, for: "second"))
        XCTAssertTrue(reopened.isShown(.info, for: "second"))
        XCTAssertTrue(reopened.isShown(.quality, for: "second"))
        XCTAssertFalse(reopened.isShown(.quality, for: "first"))
        XCTAssertTrue(reopened.isShown(.info, for: "peer"))
        XCTAssertTrue(reopened.isShown(.info, for: ""))
        preferences.setShown(true, for: .info, accountID: "first")
        XCTAssertTrue(preferences.isShown(.info, for: "first"))
        let stored = try JSONDecoder().decode([String: String].self, from: preferences.data)
        XCTAssertEqual(stored, ["first": "zoom,speed,pending,quality", "second": "speed"])
    }

    func testVideoTimeSlotsHandleUnknownFinishedAndInvalidSpeed() {
        let now = Date(timeIntervalSince1970: 84_600)
        let locale = Locale(identifier: "en_GB")
        let timeZone = TimeZone(secondsFromGMT: 0)!
        let unknown = VideoPlaybackTimeClock(position: 1.9, duration: nil, rate: .nan, now: now,
                                             locale: locale, timeZone: timeZone)
        XCTAssertEqual(unknown.label(for: .elapsed), .text("0:01"))
        for slot: VideoPlaybackTimeSlot in [.totalDuration, .timeRemaining, .endsAt] {
            XCTAssertEqual(unknown.label(for: slot), .text("0:00"))
        }

        let finished = VideoPlaybackTimeClock(position: 181, duration: 180, rate: 1, now: now,
                                              locale: locale, timeZone: timeZone)
        XCTAssertEqual(finished.label(for: .timeRemaining), .text("-0:00"))
        XCTAssertEqual(finished.label(for: .endsAt), .text("3:00"))
        let invalidSpeed = VideoPlaybackTimeClock(position: 0, duration: 180, rate: 0, now: now,
                                                  locale: locale, timeZone: timeZone)
        XCTAssertEqual(invalidSpeed.label(for: .endsAt), .endsAt("23:33"))
    }

    func testVideoTimeLayoutsPreserveOtherProfilesAndDecodePartialSettings() {
        let existing = Data("""
        {"existing":{"enabled":"true","aboveCenter":"time","belowRight":"futureSlot"},
         "second":{"aboveLeft":"elapsed","futurePosition":"futureMode"}}
        """.utf8)
        var prefs = VideoPlaybackTimePreferences(data: existing)
        let initial = prefs.layout(for: "existing")
        XCTAssertTrue(initial.isEnabled)
        XCTAssertEqual(initial[.aboveCenter], .time)
        XCTAssertEqual(initial[.belowRight], .totalDuration)
        XCTAssertFalse(prefs.layout(for: "second").isEnabled)
        XCTAssertEqual(prefs.layout(for: "second")[.aboveLeft], .elapsed)
        XCTAssertEqual(prefs.layout(for: nil), VideoPlaybackTimeLayout())
        XCTAssertEqual(VideoPlaybackTimePreferences(data: Data([0xff])).layout(for: "existing"), VideoPlaybackTimeLayout())

        var custom = initial
        custom[.aboveCenter] = .none
        custom[.belowRight] = .timeRemaining
        prefs.set(custom, for: "existing")
        let restored = VideoPlaybackTimePreferences(data: prefs.data)
        XCTAssertEqual(restored.layout(for: "existing"), custom)
        XCTAssertEqual(restored.layout(for: "second"), prefs.layout(for: "second"))
        XCTAssertTrue(String(decoding: prefs.data, as: UTF8.self).contains("futurePosition"))
    }

    func testPauseWhileScrubbingDefaultsOnAndIsLocalToTheEditedTimelineProfile() {
        let previous = Data("""
        {"family":{"enabled":"true","aboveCenter":"time","futureField":"preserve"},
         "guest":{"enabled":"true","pauseWhileScrubbing":"unknown"}}
        """.utf8)
        var preferences = VideoPlaybackTimePreferences(data: previous)
        let original = preferences.layout(for: "family")
        XCTAssertTrue(original.pauseWhileScrubbing)
        XCTAssertTrue(preferences.layout(for: "guest").pauseWhileScrubbing)
        XCTAssertTrue(preferences.layout(for: nil).pauseWhileScrubbing)

        var changed = original
        changed.pauseWhileScrubbing = false
        XCTAssertEqual(MoonbaseVideoTimeChoices(layout: changed), MoonbaseVideoTimeChoices(layout: original))
        preferences.set(changed, for: "family")
        var restored = VideoPlaybackTimePreferences(data: preferences.data)
        var updated = restored.layout(for: "family")
        XCTAssertFalse(updated.pauseWhileScrubbing)
        XCTAssertTrue(updated.isEnabled)
        XCTAssertEqual(updated[.aboveCenter], .time)
        XCTAssertTrue(restored.layout(for: "guest").pauseWhileScrubbing)
        XCTAssertTrue(String(decoding: restored.data, as: UTF8.self).contains("futureField"))

        updated.isEnabled = false
        restored.set(updated, for: "family")
        var reopened = VideoPlaybackTimePreferences(data: restored.data).layout(for: "family")
        XCTAssertFalse(reopened.pauseWhileScrubbing)
        reopened.isEnabled = true
        restored.set(reopened, for: "family")
        XCTAssertFalse(VideoPlaybackTimePreferences(data: restored.data).layout(for: "family").pauseWhileScrubbing)
    }


    func testSingleStoryboardFollowsTheThumbAndClampsBothTrackEdges() throws {
        let preferences = VideoTimelineStoryboardPreferences()
        func frame(_ fraction: Double, preferences: VideoTimelineStoryboardPreferences) throws -> CGRect {
            try XCTUnwrap(VideoTimelineStoryboardGeometry.frame(trackWidth: 320, availableHeight: 350,
                                                                 imageAspect: 9 / 16, seekFraction: fraction,
                                                                 preferences: preferences))
        }
        let start = try frame(-0.10, preferences: preferences)
        let end = try frame(1.1, preferences: preferences)
        let quarter = try frame(0.25, preferences: preferences)
        XCTAssertEqual(start.minX, 0, accuracy: 0.01)
        XCTAssertEqual(end.maxX, 320, accuracy: 0.01)
        XCTAssertEqual(quarter.midX, 7 + 0.25 * 306, accuracy: 0.01)
        XCTAssertEqual(quarter.width, 320 * (5.0 / 12), accuracy: 0.01)
        var stationary = preferences
        stationary.followsPosition = false
        XCTAssertEqual(try frame(0.80, preferences: stationary).midX, 160, accuracy: 0.01)
        XCTAssertEqual(try frame(0.10, preferences: stationary).midX, 160, accuracy: 0.01)
    }

    func testSingleStoryboardPreservesAspectAndFitsTheAvailableSurface() throws {
        func frame(width: CGFloat, height: CGFloat, size: Int, distance: Int) throws -> CGRect {
            try XCTUnwrap(VideoTimelineStoryboardGeometry.frame(
                trackWidth: width, availableHeight: height, imageAspect: 9 / 16, seekFraction: 1,
                preferences: VideoTimelineStoryboardPreferences(sizePercent: size, distancePercent: distance)
            ))
        }
        let half = try frame(width: 1_000, height: 500, size: 40, distance: 50)
        XCTAssertEqual(half.height, 250, accuracy: 0.01)
        XCTAssertEqual(half.height / half.width, 9 / 16, accuracy: 0.001)
        XCTAssertEqual(half.minY, 125, accuracy: 0.01)
        let tall = try frame(width: 240, height: 900, size: 100, distance: 100)
        XCTAssertEqual(tall.width, 240, accuracy: 0.01)
        XCTAssertEqual(tall.minY, 240, accuracy: 0.01)
        let small = try frame(width: 30, height: 18, size: 10, distance: 100)
        XCTAssertLessThanOrEqual(small.maxX, 30.01)
        XCTAssertLessThanOrEqual(small.maxY, 18.01)
        XCTAssertEqual(small.height / small.width, 9 / 16, accuracy: 0.001)
        XCTAssertNil(VideoTimelineStoryboardGeometry.frame(trackWidth: 0, availableHeight: 300,
                                                            imageAspect: 9 / 16, seekFraction: 0.5,
                                                            preferences: VideoTimelineStoryboardPreferences()))
        XCTAssertNil(VideoTimelineStoryboardGeometry.frame(trackWidth: 360, availableHeight: 300,
                                                            imageAspect: .infinity, seekFraction: 0.5,
                                                            preferences: VideoTimelineStoryboardPreferences()))
    }

    func testStoryboardLayoutPreferencesPreserveLegacyDefaultsAndStayProfileLocal() {
        let legacy = Data("""
        {"family":{"enabled":"true","pauseWhileScrubbing":"false","aboveCenter":"time","futureField":"preserve"},
         "guest":{"enabled":"true","storyboardSizePercent":"0","storyboardDistancePercent":"150"}}
        """.utf8)
        var preferences = VideoPlaybackTimePreferences(data: legacy)
        let original = preferences.layout(for: "family")
        XCTAssertEqual(original.storyboard, VideoTimelineStoryboardPreferences(sizePercent: 30, distancePercent: 0,
                                                                                followsPosition: true))
        XCTAssertEqual(preferences.layout(for: "guest").storyboard.sizePercent, 10)
        XCTAssertEqual(preferences.layout(for: "guest").storyboard.distancePercent, 100)
        XCTAssertTrue(preferences.layout(for: "guest").storyboard.followsPosition)
        var changed = original
        changed.storyboard = VideoTimelineStoryboardPreferences(sizePercent: 70, distancePercent: 35, followsPosition: false)
        XCTAssertEqual(MoonbaseVideoTimeChoices(layout: changed), MoonbaseVideoTimeChoices(layout: original))
        preferences.set(changed, for: "family")
        let restored = VideoPlaybackTimePreferences(data: preferences.data)
        XCTAssertEqual(restored.layout(for: "family"), changed)
        XCTAssertFalse(restored.layout(for: "family").pauseWhileScrubbing)
        XCTAssertTrue(restored.layout(for: "guest").pauseWhileScrubbing)
        XCTAssertEqual(restored.layout(for: "guest"), preferences.layout(for: "guest"))
        XCTAssertTrue(String(decoding: restored.data, as: UTF8.self).contains("futureField"))
    }


    func testStoryboardFilmstripUsesStableSlotsAndTheConfiguredForwardSkip() throws {
        let frame = CGRect(x: 95, y: 30, width: 134, height: 75)
        let base = VideoTimelineStoryboardGeometry.stripSlots(center: frame, trackWidth: 324, position: 110,
                                                              duration: 180, skipInterval: 30, reversed: false)
        XCTAssertEqual(base.map(\.index), [-1, 0, 1])
        XCTAssertEqual(base.map(\.position), [80, 110, 140])
        XCTAssertEqual(base.map(\.frame.minX), [-43, 95, 233])
        XCTAssertEqual(base.first(where: { $0.index == 0 })?.frame, frame)

        let moved = VideoTimelineStoryboardGeometry.stripSlots(center: frame, trackWidth: 324, position: 110.016,
                                                               duration: 180, skipInterval: 15, reversed: false)
        XCTAssertEqual(moved.map(\.index), base.map(\.index))
        XCTAssertEqual(moved.map(\.position), [95.016, 110.016, 125.016])
        let reversed = VideoTimelineStoryboardGeometry.stripSlots(center: frame, trackWidth: 324, position: 110,
                                                                  duration: 180, skipInterval: 30, reversed: true)
        XCTAssertEqual(reversed.map(\.index), [1, 0, -1])
        XCTAssertEqual(reversed.map(\.position), [140, 110, 80])
    }

    func testStoryboardFilmstripNeverRequestsOutsideSourceTimeOrItsSamplingBound() {
        let trackWidth: CGFloat = 340
        let nearStart = VideoTimelineStoryboardGeometry.stripSlots(
            center: CGRect(x: 120, y: 0, width: 80, height: 45), trackWidth: trackWidth,
            position: 10, duration: 130, skipInterval: 30, reversed: false
        )
        XCTAssertNil(nearStart.first(where: { $0.index == -1 })?.position)
        XCTAssertEqual(nearStart.first(where: { $0.index == 0 })?.position, 10)
        XCTAssertEqual(nearStart.first(where: { $0.index == 1 })?.position, 40)
        let nearEnd = VideoTimelineStoryboardGeometry.stripSlots(
            center: CGRect(x: 188, y: 0, width: 134, height: 75), trackWidth: trackWidth,
            position: 100, duration: 130, skipInterval: 30, reversed: false
        )
        XCTAssertGreaterThan(nearEnd.filter { $0.index < 0 }.count, nearEnd.filter { $0.index > 0 }.count)
        XCTAssertEqual(nearEnd.first(where: { $0.index == 1 })?.position, 130)
        let outsideEnd = VideoTimelineStoryboardGeometry.stripSlots(
            center: CGRect(x: 120, y: 0, width: 80, height: 45), trackWidth: trackWidth,
            position: 101, duration: 130, skipInterval: 30, reversed: false
        )
        XCTAssertNil(outsideEnd.first(where: { $0.index == 1 })?.position)
        let tinyTile = VideoTimelineStoryboardGeometry.stripSlots(
            center: CGRect(x: 495, y: 0, width: 10, height: 10), trackWidth: 1_000,
            position: 300, duration: 600, skipInterval: 30, reversed: false
        )
        XCTAssertEqual(tinyTile.map(\.index), Array(-4...4))
    }

    func testStoryboardFilmstripIsProfileLocalAndSingleIsTheLegacyDefault() {
        let saved = Data("""
        {"family":{"enabled":"true","pauseWhileScrubbing":"false","storyboardSizePercent":"60", "storyboardDistancePercent":"25", "storyboardFollowsPosition":"false"},
         "guest":{"enabled":"true","storyboardMode":"future"}}
        """.utf8)
        var preferences = VideoPlaybackTimePreferences(data: saved)
        let previous = preferences.layout(for: "family")
        XCTAssertEqual(previous.storyboard.mode, .single)
        XCTAssertEqual(preferences.layout(for: "guest").storyboard.mode, .single)
        var changed = previous
        changed.storyboard.mode = .strip
        XCTAssertEqual(MoonbaseVideoTimeChoices(layout: changed), MoonbaseVideoTimeChoices(layout: previous))
        preferences.set(changed, for: "family")
        let restored = VideoPlaybackTimePreferences(data: preferences.data)
        XCTAssertEqual(restored.layout(for: "family"), changed)
        XCTAssertEqual(restored.layout(for: "guest").storyboard.mode, .single)
        XCTAssertEqual(restored.layout(for: "family").storyboard.sizePercent, 60)
        XCTAssertFalse(restored.layout(for: "family").storyboard.followsPosition)
        XCTAssertFalse(restored.layout(for: "family").pauseWhileScrubbing)
    }


    func testFullStoryboardPreservesPictureAspectAtPortraitAndLandscapeEdges() throws {
        let portrait = CGRect(x: 13, y: 24, width: 390, height: 844)
        let tile = CGSize(width: 120, height: 68)
        let fitted = try XCTUnwrap(VideoTimelineStoryboardGeometry.fullPictureFrame(in: portrait, pictureSize: tile))
        XCTAssertEqual(fitted.minX, portrait.minX, accuracy: 0.01)
        XCTAssertEqual(fitted.maxX, portrait.maxX, accuracy: 0.01)
        XCTAssertEqual(fitted.midY, portrait.midY, accuracy: 0.01)
        XCTAssertEqual(fitted.height, 221, accuracy: 0.01)

        let landscape = CGRect(x: 30, y: 12, width: 844, height: 390)
        let wide = try XCTUnwrap(VideoTimelineStoryboardGeometry.fullPictureFrame(in: landscape, pictureSize: tile))
        XCTAssertEqual(wide.minY, landscape.minY, accuracy: 0.01)
        XCTAssertEqual(wide.maxY, landscape.maxY, accuracy: 0.01)
        XCTAssertEqual(wide.midX, landscape.midX, accuracy: 0.01)
        XCTAssertEqual(wide.width / wide.height, 120 / 68, accuracy: 0.001)
        XCTAssertNil(VideoTimelineStoryboardGeometry.fullPictureFrame(in: .zero, pictureSize: tile))
        XCTAssertNil(VideoTimelineStoryboardGeometry.fullPictureFrame(in: portrait, pictureSize: .zero))
    }

    func testFullStoryboardCoverRejectsReleasedOrRetiredScope() throws {
        let scope = UUID()
        let token = UUID()
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        var callbacks = 0
        let frame = VideoTimelineFullStoryboardFrame(scope: scope, image: image, scrubID: token, onVisible: { callbacks += 1 })
        frame.notifyVisible(ifCurrent: nil)
        frame.notifyVisible(ifCurrent: .init(scope: scope, image: image, scrubID: UUID()))
        frame.notifyVisible(ifCurrent: .init(scope: UUID(), image: image, scrubID: token))
        XCTAssertEqual(callbacks, 0)
        frame.notifyVisible(ifCurrent: frame)
        XCTAssertEqual(callbacks, 1)
        XCTAssertTrue(frame.canPresent(on: scope, whileDragging: true))
        XCTAssertEqual(frame.scrubID, token)
        XCTAssertFalse(frame.canPresent(on: scope, whileDragging: false))
        XCTAssertFalse(frame.canPresent(on: UUID(), whileDragging: true))
        XCTAssertFalse(frame.canPresent(on: nil, whileDragging: true))
    }

    func testFullStoryboardModeStaysLocalAndKeepsCompactLayoutChoices() {
        let legacy = Data("""
        {"family":{"enabled":"true","pauseWhileScrubbing":"false","storyboardMode":"strip",
                   "storyboardSizePercent":"70","storyboardDistancePercent":"25","storyboardFollowsPosition":"false"},
         "guest":{"enabled":"true"}}
        """.utf8)
        var preferences = VideoPlaybackTimePreferences(data: legacy)
        let original = preferences.layout(for: "family")
        var full = original
        full.storyboard.mode = .full
        XCTAssertEqual(MoonbaseVideoTimeChoices(layout: full), MoonbaseVideoTimeChoices(layout: original))
        preferences.set(full, for: "family")
        var restored = VideoPlaybackTimePreferences(data: preferences.data)
        var compact = restored.layout(for: "family")
        XCTAssertEqual(compact, full)
        XCTAssertEqual(restored.layout(for: "guest").storyboard.mode, .single)
        XCTAssertTrue(restored.layout(for: "guest").pauseWhileScrubbing)
        compact.storyboard.mode = .strip
        restored.set(compact, for: "family")
        XCTAssertEqual(VideoPlaybackTimePreferences(data: restored.data).layout(for: "family"), original)
    }


    func testDisabledStoryboardKeepsTimelineAndScopedPreviewChoices() {
        let data = Data("""
        {"first":{"enabled":"true","storyboardMode":"full","pauseWhileScrubbing":"true",
                  "storyboardSizePercent":"60","storyboardDistancePercent":"25","storyboardFollowsPosition":"false",
                  "aboveCenter":"time"},"second":{"enabled":"true","storyboardMode":"strip"}}
        """.utf8)
        var preferences = VideoPlaybackTimePreferences(data: data)
        let previous = preferences.layout(for: "first")
        var disabled = previous
        disabled.storyboard.mode = .disabled
        XCTAssertFalse(disabled.storyboard.mode.showsPreview)
        XCTAssertTrue(VideoTimelineStoryboardMode.single.showsPreview)
        XCTAssertTrue(VideoTimelineStoryboardMode.strip.showsPreview)
        XCTAssertTrue(VideoTimelineStoryboardMode.full.showsPreview)
        XCTAssertEqual(MoonbaseVideoTimeChoices(layout: disabled), MoonbaseVideoTimeChoices(layout: previous))
        preferences.set(disabled, for: "first")
        var reopened = VideoPlaybackTimePreferences(data: preferences.data)
        var resumed = reopened.layout(for: "first")
        XCTAssertEqual(resumed, disabled)
        XCTAssertTrue(resumed.isEnabled)
        XCTAssertTrue(resumed.pauseWhileScrubbing)
        XCTAssertEqual(reopened.layout(for: "second"), preferences.layout(for: "second"))
        XCTAssertEqual(reopened.layout(for: nil).storyboard.mode, .single)
        resumed.storyboard.mode = .full
        reopened.set(resumed, for: "first")
        XCTAssertEqual(VideoPlaybackTimePreferences(data: reopened.data).layout(for: "first"), previous)
    }

    func testPlexSeekPreviewIsAnIndependentProfileOptIn() throws {
        let previous = Data(#"{"old":{"enabled":"true","storyboardMode":"single"}}"#.utf8)
        var preferences = VideoPlaybackTimePreferences(data: previous)
        XCTAssertTrue(preferences.layout(for: "old").isEnabled)
        XCTAssertFalse(preferences.layout(for: "old").plexSeekPreview)
        var personal = preferences.layout(for: "plex")
        personal.isEnabled = true
        personal.plexSeekPreview = true
        preferences.set(personal, for: "plex")
        let stored = VideoPlaybackTimePreferences(data: preferences.data)
        XCTAssertTrue(stored.layout(for: "plex").plexSeekPreview)
        XCTAssertFalse(stored.layout(for: "old").plexSeekPreview)
        XCTAssertFalse(stored.layout(for: nil).plexSeekPreview)
    }

}
