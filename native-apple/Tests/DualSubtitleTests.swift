import AVFoundation
import XCTest
@testable import MoonfinNative

final class DualSubtitleTests: XCTestCase {
    // Translates Flutter track_picker eligibility and PlaybackManager's same-track rule.
    func testSecondaryPickerOffersOnlyDistinctSupportedTextSidecars() throws {
        let streams = try JSONDecoder().decode(PlaybackSubtitleTrack.MediaStreams.self, from: Data("""
        [
          {"Type":"Subtitle","Index":1,"Codec":"srt","IsExternal":true,"Title":"English"},
          {"Type":"Subtitle","Index":2,"Codec":"webvtt","IsExternal":true,"Title":"French"},
          {"Type":"Subtitle","Index":3,"Codec":"ass","IsExternal":true,"Title":"Styled"},
          {"Type":"Subtitle","Index":4,"Codec":"pgssub","IsExternal":true,"Title":"Image"},
          {"Type":"Subtitle","Index":5,"Codec":"srt","IsExternal":false,"Title":"Built-in"}
        ]
        """.utf8))
        XCTAssertEqual(streams.tracks.map(\.id), [1, 2, 3])
        XCTAssertEqual(SecondarySubtitleRules.availableTracks(streams.tracks, primary: nil).map(\.id), [1, 2])
        XCTAssertEqual(SecondarySubtitleRules.availableTracks(streams.tracks, primary: 1).map(\.id), [2])
    }

    // Translates Flutter's 100 ms adjustment, ±5 second limit and 0–6% stacking separation.
    func testSecondaryTimingAndStyleBounds() {
        XCTAssertEqual(SecondarySubtitleRules.delay(100), 5)
        XCTAssertEqual(SecondarySubtitleRules.delay(-100), -5)
        XCTAssertEqual(SecondarySubtitleRules.delay(.nan), 0)
        XCTAssertEqual(SecondarySubtitleRules.cueTime(mediaTime: 10, delay: 0.1), 9.9, accuracy: 0.0001)
        XCTAssertEqual(SecondarySubtitleRules.cueTime(mediaTime: 10, delay: -0.1), 10.1, accuracy: 0.0001)

        var appearance = SecondarySubtitleAppearance()
        appearance.separation = 0.50
        XCTAssertEqual(appearance.renderedSeparation, 0.06)
        XCTAssertEqual(appearance.spacing(forHeight: 1_000), 68, accuracy: 0.0001)
        appearance.separation = -0.5
        XCTAssertEqual(appearance.spacing(forHeight: 1_000), 8, accuracy: 0.0001)
        appearance.foreground = .yellow
        appearance.textSize = 26
        let reopened = SecondarySubtitleAppearance(data: appearance.data)
        let style = reopened.style(basedOn: CaptionAppearance())
        XCTAssertEqual(style.renderedTextSize, 26)
        XCTAssertEqual(style.foreground, .yellow)
    }

    @MainActor
    func testOfflineTracksStayIndependentAndShareTheEditedMediaTimeline() async throws {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let english = try writeCaption("English", in: folder)
        let french = try writeCaption("French", in: folder)
        var request = PlaybackRequest(title: "Offline Fixture", itemID: "fixture", serverURL: nil, userID: "",
                                      authorization: "", accessToken: "", usesJellyfinEDL: false,
                                      runtimeTicks: 180_000_000, localURL: media)
        request.offlineSubtitles = [PlaybackSubtitleTrack(id: 1, title: "English", localFile: english),
                                    PlaybackSubtitleTrack(id: 2, title: "French", localFile: french)]
        let session = NativePlayerSession(request: request, startsPaused: true, editLoader: { _, _ in
            try EdlPlaybackPolicy.parse("5 7 0")
        })
        defer { session.stop() }
        await session.start()
        session.selectExternalSubtitle(1)
        session.selectSecondaryExternalSubtitle(2)
        try await waitUntil { session.subtitleText == "English start" && session.secondarySubtitleText == "French start" }

        await session.seekFromNavigation(to: 5.5)
        XCTAssertEqual(session.subtitleText, "English after")
        XCTAssertEqual(session.secondarySubtitleText, "French after")

        session.setSecondarySubtitleDelay(0.1)
        XCTAssertEqual(session.subtitleText, "English after")
        XCTAssertNil(session.secondarySubtitleText)
        await session.seekFromNavigation(to: 7.5)
        XCTAssertEqual(session.secondarySubtitleText, "French after")
        session.selectSecondaryExternalSubtitle(1)
        XCTAssertNil(session.selectedSecondaryExternalSubtitle)
        XCTAssertNil(session.secondarySubtitleText)
        XCTAssertEqual(session.subtitleText, "English after")

        session.selectSecondaryExternalSubtitle(2)
        try await waitUntil { session.secondarySubtitleText == "French after" }
        session.selectExternalSubtitle(2)
        XCTAssertNil(session.selectedSecondaryExternalSubtitle)
        XCTAssertNil(session.secondarySubtitleText)
        try await waitUntil { session.subtitleText == "French after" }
        session.stop()
        XCTAssertNil(session.subtitleText)
        XCTAssertNil(session.secondarySubtitleText)
        XCTAssertEqual(session.secondarySubtitleDelay, 0)
    }

    private func writeCaption(_ label: String, in folder: URL) throws -> URL {
        let file = folder.appending(path: label + ".js")
        try Data("""
        {"TrackEvents":[
          {"StartPositionTicks":0,"EndPositionTicks":30000000,"Text":"\(label) start"},
          {"StartPositionTicks":70000000,"EndPositionTicks":90000000,"Text":"\(label) after"}
        ]}
        """.utf8).write(to: file)
        return file
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<60 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("The subtitle did not appear.")
    }
}
