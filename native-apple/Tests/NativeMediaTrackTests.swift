import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class NativeMediaTrackTests: XCTestCase {
    func testSelectsActualAudioAndEmbeddedSubtitleOptionsOnTheActiveItem() async throws {
        let folder = try await makeLocalFixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = NativePlayerSession(request: request(in: folder), startsPaused: true)
        defer { session.stop() }
        await session.start()
        let item = try XCTUnwrap(session.player.currentItem)
        try await wait("AVPlayer did not expose both audio and embedded subtitle tracks.") {
            session.audioTracks.count == 2 && session.embeddedSubtitleTracks.count >= 2
        }
        XCTAssertEqual(session.audioTracks.map { language($0.languageTag) }, ["en", "ja"])
        XCTAssertEqual(Set(session.embeddedSubtitleTracks.compactMap { language($0.languageTag) }), ["en", "fr"])

        let japaneseAudio = try XCTUnwrap(session.audioTracks.last)
        session.selectAudioTrack(japaneseAudio.id)
        let audio = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let audioGroup = try XCTUnwrap(audio)
        try await wait("The active AVPlayer item did not select Japanese audio.") {
            self.language(item.currentMediaSelection.selectedMediaOption(in: audioGroup)?.extendedLanguageTag) == "ja"
                && session.selectedAudioTrack == japaneseAudio.id
        }
        let subtitles = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let subtitleGroup = try XCTUnwrap(subtitles)
        let french = try caption(language: "fr", in: subtitleGroup, session: session)
        session.selectEmbeddedSubtitle(french.track.id)
        try await wait("The active AVPlayer item did not select the full French embedded subtitle.") {
            item.currentMediaSelection.selectedMediaOption(in: subtitleGroup) == french.option
                && session.selectedEmbeddedSubtitle == french.track.id
        }
        XCTAssertTrue(session.player.currentItem === item)
        XCTAssertEqual(session.navigationPosition, 0, accuracy: 0.25)
        XCTAssertEqual(session.player.rate, 0)

        session.selectEmbeddedSubtitle(nil)
        try await wait("Turning subtitles off left an embedded subtitle selected.") {
            item.currentMediaSelection.selectedMediaOption(in: subtitleGroup) == nil && session.selectedEmbeddedSubtitle == nil
        }
        item.select(audioGroup.options.first, in: audioGroup)
        try await wait("A selection made by AVKit did not refresh the app’s track picker.") {
            session.selectedAudioTrack == session.audioTracks.first?.id
        }
        session.stop()
        XCTAssertTrue(session.audioTracks.isEmpty)
        XCTAssertTrue(session.embeddedSubtitleTracks.isEmpty)
    }

    func testSelectingEmbeddedSubtitlesWithActiveEditsReplacesExternalTextWithoutChangingTimeline() async throws {
        let folder = try await makeLocalFixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let external = folder.appending(path: "external.js")
        try Data("""
        {"TrackEvents":[{"StartPositionTicks":40000000,"EndPositionTicks":60000000,"Text":"Fixture external cue"}]}
        """.utf8).write(to: external)
        var request = request(in: folder)
        request.offlineSubtitles = [PlaybackSubtitleTrack(id: 24, title: "External Fixture", localFile: external)]
        let edits = try EdlPlaybackPolicy.parse("1 2 0\n4 6 1\n")
        let session = NativePlayerSession(request: request, startsPaused: true, editLoader: { _, _ in edits })
        defer { session.stop() }
        await session.start()
        let item = try XCTUnwrap(session.player.currentItem)
        try await wait("The edited playback did not populate its embedded tracks.") {
            session.embeddedSubtitleTracks.count >= 2 && item.status == .readyToPlay
        }
        let subtitles = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let subtitleGroup = try XCTUnwrap(subtitles)
        let english = try caption(language: "en", in: subtitleGroup, session: session)
        let french = try caption(language: "fr", in: subtitleGroup, session: session)
        session.selectEmbeddedSubtitle(english.track.id)
        session.selectExternalSubtitle(24)
        await session.seekFromNavigation(to: 4.5)
        try await wait("The external caption did not replace the active embedded caption.") {
            session.subtitleText == "Fixture external cue" && session.selectedEmbeddedSubtitle == nil
        }
        XCTAssertTrue(session.player.isMuted)

        session.selectEmbeddedSubtitle(french.track.id)
        try await wait("The embedded caption did not replace the external caption.") {
            item.currentMediaSelection.selectedMediaOption(in: subtitleGroup) == french.option
                && session.selectedExternalSubtitle == nil && session.subtitleText == nil
        }
        let japanese = try XCTUnwrap(session.audioTracks.first { language($0.languageTag) == "ja" })
        session.selectAudioTrack(japanese.id)
        try await wait("The alternate audio track did not survive the EDL mute range.") { session.selectedAudioTrack == japanese.id }
        XCTAssertTrue(session.player.currentItem === item)
        XCTAssertTrue(session.player.isMuted)
        XCTAssertEqual(session.navigationPosition, 4.5, accuracy: 0.25)
        await session.seekFromNavigation(to: 1.5)
        XCTAssertEqual(session.navigationPosition, 2, accuracy: 0.25)
        XCTAssertFalse(session.player.isMuted)
        XCTAssertEqual(session.selectedEmbeddedSubtitle, french.track.id)

        session.selectExternalSubtitle(24)
        await session.seekFromNavigation(to: 4.5)
        try await wait("The external caption did not start again.") { session.subtitleText == "Fixture external cue" }
        item.select(english.option, in: subtitleGroup)
        try await wait("An AVKit subtitle selection left a second primary subtitle visible.") {
            session.selectedEmbeddedSubtitle == english.track.id && session.selectedExternalSubtitle == nil && session.subtitleText == nil
        }
        XCTAssertTrue(session.player.isMuted)
    }

    private func caption(language code: String, in group: AVMediaSelectionGroup, session: NativePlayerSession) throws
        -> (track: NativeMediaTrack, option: AVMediaSelectionOption) {
        let option = try XCTUnwrap(group.options.first {
            language($0.extendedLanguageTag) == code && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
        })
        let track = try XCTUnwrap(session.embeddedSubtitleTracks.first { $0.title == option.displayName })
        return (track, option)
    }

    private func request(in folder: URL) -> PlaybackRequest {
        PlaybackRequest(title: "Native Track Fixture", itemID: "tracks", serverURL: nil, userID: "", authorization: "",
                        accessToken: "", usesJellyfinEDL: false, runtimeTicks: 450_000_000, localURL: folder.appending(path: "tracks.mp4"))
    }

    private func language(_ tag: String?) -> String? {
        tag.map { Locale(identifier: $0).language.languageCode?.identifier } ?? nil
    }

    private func makeLocalFixture() async throws -> URL {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_NATIVE_TRACK_FIXTURE_URL"],
              let base = URL(string: address), base.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local multitrack fixture.")
        }
        let (data, response) = try await URLSession.shared.data(from: base.appending(path: "tracks.mp4"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: "tracks.mp4"))
        return folder
    }

    private func wait(_ message: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(9)
        repeat {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(75))
        } while ContinuousClock.now < deadline
        throw PlaybackFailure(message)
    }
}
