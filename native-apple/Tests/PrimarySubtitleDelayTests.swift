import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class PrimarySubtitleDelayTests: XCTestCase {
    // lib/playback/subtitle_cues.dart and test/playback/subtitle_cues_test.dart
    func testCuePreviewMovesTheBarsWhileTheSourceClockAndRulerStayFixed() throws {
        let cues = try PlaybackSubtitleCues.readable(Self.primary)
        let neutral = cues.preview(at: 7, delayMilliseconds: 0)
        let later = cues.preview(at: 7, delayMilliseconds: 100)
        let earlier = cues.preview(at: 7, delayMilliseconds: -500)

        XCTAssertEqual(neutral.start, 2)
        XCTAssertEqual(neutral.playhead, 0.5, accuracy: 0.0001)
        XCTAssertEqual(later.playhead, neutral.playhead, accuracy: 0.0001)
        XCTAssertEqual(earlier.playhead, neutral.playhead, accuracy: 0.0001)
        XCTAssertEqual(neutral.bars.first(where: \.active)?.text, "At the edited boundary")
        XCTAssertEqual(later.bars.first(where: \.active)?.text, "Before the boundary")
        XCTAssertEqual(earlier.bars.first(where: \.active)?.text, "Next cue")
        let original = try XCTUnwrap(neutral.bars.last?.left)
        XCTAssertEqual(try XCTUnwrap(later.bars.last?.left), original + 0.01, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(earlier.bars.last?.left), original - 0.05, accuracy: 0.0001)
        let opening = cues.preview(at: 2, delayMilliseconds: 0)
        XCTAssertEqual(opening.start, 0)
        XCTAssertEqual(opening.playhead, 0.2, accuracy: 0.0001)
    }

    // packages/playback_core/lib/src/player_backend.dart SubtitleDelayState
    @MainActor
    func testOnlyThePrimaryCaptionTimingChangesAtTheSameEditedPlaybackPosition() async throws {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let primary = folder.appending(path: "primary.js")
        let secondary = folder.appending(path: "secondary.js")
        try Self.primary.write(to: primary)
        try Self.secondary.write(to: secondary)
        var request = PlaybackRequest(title: "Delay Fixture", itemID: "fixture", serverURL: nil, userID: "",
                                      authorization: "", accessToken: "", usesJellyfinEDL: false,
                                      runtimeTicks: 180_000_000, localURL: media)
        request.offlineSubtitles = [PlaybackSubtitleTrack(id: 1, title: "Primary", localFile: primary),
                                    PlaybackSubtitleTrack(id: 2, title: "Secondary", localFile: secondary)]
        let session = NativePlayerSession(request: request, startsPaused: true, editLoader: { _, _ in
            try EdlPlaybackPolicy.parse("5 7 0")
        })
        defer { session.stop() }
        await session.start()
        XCTAssertFalse(session.offersPrimarySubtitleDelay)
        session.selectExternalSubtitle(1)
        session.selectSecondaryExternalSubtitle(2)
        for _ in 0..<60 where session.subtitleText != "Opening cue" || session.secondarySubtitleText != "Secondary opening" {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(session.subtitleText, "Opening cue")
        XCTAssertEqual(session.secondarySubtitleText, "Secondary opening")
        XCTAssertTrue(session.offersPrimarySubtitleDelay)
        session.setSecondarySubtitleDelay(0.2)

        await session.seekFromNavigation(to: 5.5)
        XCTAssertEqual(session.navigationPosition, 7, accuracy: 0.03)
        let item = try XCTUnwrap(session.player.currentItem)
        let position = session.navigationPosition
        let current = item.currentTime().seconds
        XCTAssertEqual(session.subtitleText, "At the edited boundary")
        XCTAssertEqual(session.secondarySubtitleText, "Secondary boundary")

        session.setPrimarySubtitleDelay(100)
        XCTAssertEqual(session.subtitleText, "Before the boundary")
        XCTAssertEqual(session.primarySubtitleDelayMilliseconds, 100)
        session.setPrimarySubtitleDelay(-500)
        XCTAssertEqual(session.subtitleText, "Next cue")
        XCTAssertEqual(session.primarySubtitleDelayMilliseconds, -500)
        XCTAssertEqual(session.secondarySubtitleText, "Secondary boundary")
        XCTAssertEqual(session.secondarySubtitleDelay, 0.2)
        XCTAssertTrue(session.player.currentItem === item)
        XCTAssertEqual(session.navigationPosition, position, accuracy: 0.001)
        XCTAssertEqual(item.currentTime().seconds, current, accuracy: 0.001)
        XCTAssertEqual(session.player.rate, 0)

        session.setPrimarySubtitleDelay(0)
        XCTAssertEqual(session.subtitleText, "At the edited boundary")
        session.setPrimarySubtitleDelay(500)
        session.selectExternalSubtitle(nil)
        XCTAssertFalse(session.offersPrimarySubtitleDelay)
        XCTAssertEqual(session.primarySubtitleDelayMilliseconds, 500)
        session.stop()
        XCTAssertEqual(session.primarySubtitleDelayMilliseconds, 0)
    }

    private static let primary = Data(#"""
        {"TrackEvents":[
          {"StartPositionTicks":0,"EndPositionTicks":30000000,"Text":"Opening cue"},
          {"StartPositionTicks":68000000,"EndPositionTicks":70000000,"Text":"Before the boundary"},
          {"StartPositionTicks":70000000,"EndPositionTicks":73500000,"Text":"At the edited boundary"},
          {"StartPositionTicks":74000000,"EndPositionTicks":90000000,"Text":"Next cue"}
        ]}
        """#.utf8)

    private static let secondary = Data(#"""
        {"TrackEvents":[
          {"StartPositionTicks":0,"EndPositionTicks":30000000,"Text":"Secondary opening"},
          {"StartPositionTicks":67500000,"EndPositionTicks":72500000,"Text":"Secondary boundary"}
        ]}
        """#.utf8)
}

extension PrimarySubtitleDelayTests {
    func testSiloSidecarDelayMovesCueTextAroundTheSameNonzeroSourceClock() throws {
        let cues = try PlaybackSubtitleCues.sidecar(Data(#"""
            WEBVTT

            00:01:27.800 --> 00:01:28.000
            Before anchor

            00:01:28.000 --> 00:01:28.300
            After anchor

            """#.utf8), format: .webvtt, offset: 0)
        let plan = try siloSubtitleDelayPlan(offset: 81)
        let replacement = try siloSubtitleDelayPlan(offset: 85)
        XCTAssertEqual(plan.sourcePosition(7), 88)
        XCTAssertEqual(replacement.sourcePosition(3), 88)
        XCTAssertEqual(plan.subtitleText(cues, playerSeconds: 7, delayMilliseconds: 100), "Before anchor")
        XCTAssertEqual(plan.subtitleText(cues, playerSeconds: 7, delayMilliseconds: -100), "After anchor")
        XCTAssertEqual(replacement.subtitleText(cues, playerSeconds: 3, delayMilliseconds: 100), "Before anchor")
        XCTAssertEqual(replacement.subtitleText(cues, playerSeconds: 3, delayMilliseconds: -100), "After anchor")

        let later = try XCTUnwrap(plan.subtitlePreview(cues, playerSeconds: 7, delayMilliseconds: 100))
        let earlier = try XCTUnwrap(replacement.subtitlePreview(cues, playerSeconds: 3, delayMilliseconds: -100))
        XCTAssertEqual(later.start, 83)
        XCTAssertEqual(earlier.start, later.start)
        XCTAssertEqual(later.playhead, earlier.playhead)
        XCTAssertEqual(later.bars.first(where: \.active)?.text, "Before anchor")
        XCTAssertEqual(earlier.bars.first(where: \.active)?.text, "After anchor")
        XCTAssertNil(plan.subtitlePreview(cues, playerSeconds: .nan, delayMilliseconds: 100))
        let burned = try siloSubtitleDelayPlan(offset: 81, burnsCaptions: true)
        XCTAssertNil(burned.subtitlePreview(cues, playerSeconds: 7, delayMilliseconds: 100))
        XCTAssertEqual(burned.subtitleText(cues, playerSeconds: 7, delayMilliseconds: 100), "After anchor")
    }

    private func siloSubtitleDelayPlan(offset: Double, burnsCaptions: Bool = false) throws -> SiloPlaybackPlan {
        let embedded = SiloEmbeddedSubtitles(choices: [], selected: nil, sidecar: nil, missingSidecar: false,
                                             burnedSubtitleID: burnsCaptions ? "burned-bitmap" : nil)
        return SiloPlaybackPlan(url: try XCTUnwrap(URL(string: "https://silo.example/stream.m3u8")),
                                fileID: "exact-file", startSeconds: 0, timelineOffset: offset,
                                canChangeQuality: true, isHLS: true, supportsServerAudioSelection: false,
                                selectedAudioID: nil, subtitles: [], selectedSubtitleID: nil,
                                embeddedSubtitles: embedded, sourceDuration: nil, roomReanchorDuration: nil)
    }
}
