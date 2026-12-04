import AVFoundation
import XCTest
@testable import MoonfinNative

final class NativeMediaBarPreviewTests: XCTestCase {
    func testPreviewAndAudioAreOffByDefaultAndStoredPerProfile() {
        let old = Data(#"{"profiles":{"viewer":"gallery","other":"moonfin"}}"#.utf8)
        var preferences = NativeMediaBarPreferences(data: old)
        XCTAssertEqual(preferences.preview(for: "viewer"), .init(enabled: false, playsAudio: false))
        preferences.setPreview(.init(enabled: true, playsAudio: false), for: "viewer")
        preferences.setPreview(.init(enabled: false, playsAudio: true), for: "other")
        let loaded = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(loaded.preview(for: "viewer"), .init(enabled: true, playsAudio: false))
        XCTAssertEqual(loaded.preview(for: "other"), .init(enabled: false, playsAudio: true))
        XCTAssertEqual(loaded.preview(for: "foreign"), .init(enabled: false, playsAudio: false))
        XCTAssertEqual(loaded.mode(for: "viewer"), .gallery)
    }

    func testTrailerVolumeAndCaptionsAreBackwardCompatibleAndProfileScoped() {
        let old = Data(#"{"profiles":{"viewer":"gallery"},"previewByProfile":{"viewer":{"enabled":true,"playsAudio":false}}}"#.utf8)
        var preferences = NativeMediaBarPreferences(data: old)
        XCTAssertEqual(preferences.preview(for: "viewer"), .init(enabled: true, playsAudio: false,
                                                                 volumePercent: 100, showsCaptions: false))
        preferences.setPreview(.init(enabled: true, playsAudio: true, volumePercent: 35, showsCaptions: true), for: "viewer")
        let stored = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(stored.preview(for: "viewer"), .init(enabled: true, playsAudio: true,
                                                            volumePercent: 35, showsCaptions: true))
        XCTAssertEqual(stored.preview(for: "other"), .init(enabled: false, playsAudio: false,
                                                           volumePercent: 100, showsCaptions: false))
        XCTAssertEqual(stored.mode(for: "viewer"), .gallery)

        let outOfRange = Data(#"{"profiles":{},"previewByProfile":{"high":{"volumePercent":120},"low":{"volumePercent":-8}}}"#.utf8)
        let clamped = NativeMediaBarPreferences(data: outOfRange)
        XCTAssertEqual(clamped.preview(for: "high").volumePercent, 100)
        XCTAssertEqual(clamped.preview(for: "low").volumePercent, 0)
    }

    @MainActor
    func testVolumeAndMuteApplyOnlyToThePreviewPlayer() {
        let preview = AVPlayer()
        let fullTitle = AVPlayer()
        NativeMediaBarPreviewOutput.applyAudio(.init(volumePercent: 35), to: preview)
        XCTAssertTrue(preview.isMuted)
        XCTAssertEqual(preview.volume, 0.35, accuracy: 0.001)

        NativeMediaBarPreviewOutput.applyAudio(.init(playsAudio: true, volumePercent: 35), to: preview)
        XCTAssertFalse(preview.isMuted)
        XCTAssertEqual(preview.volume, 0.35, accuracy: 0.001)
        NativeMediaBarPreviewOutput.applyAudio(.init(playsAudio: true, volumePercent: 0), to: preview)
        XCTAssertEqual(preview.volume, 0, accuracy: 0.001)
        XCTAssertFalse(fullTitle.isMuted)
        XCTAssertEqual(fullTitle.volume, 1, accuracy: 0.001)
    }

    @MainActor
    func testRealTrailerSelectsThePreferredCaptionAndClearsItWhenDisabled() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_PREVIEW_FIXTURE_URL"],
              let base = URL(string: address), base.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Media Bar trailer fixture.")
        }
        let source = base.appending(path: "scope/Videos/preview-trailer/stream")
        var parts = try XCTUnwrap(URLComponents(url: source, resolvingAgainstBaseURL: false))
        parts.queryItems = [URLQueryItem(name: "api_key", value: "scope-fixture-token"),
                            URLQueryItem(name: "Static", value: "true"),
                            URLQueryItem(name: "MediaSourceId", value: "preview-source"),
                            URLQueryItem(name: "PlaySessionId", value: "preview-session")]
        let item = AVPlayerItem(url: try XCTUnwrap(parts.url))
        var renderedText: String?
        let captions = NativeMediaBarCaptionOutput { renderedText = $0 }
        item.add(captions.output)
        let player = AVPlayer(playerItem: item)
        defer {
            player.pause()
            item.remove(captions.output)
        }
        player.isMuted = true

        let available = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(available)
        let expected = try XCTUnwrap(group.options.first {
            $0.locale?.language.languageCode?.identifier == "fr" && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
        })
        await NativeMediaBarPreviewOutput.selectCaptions(true, on: item, preferredLanguages: ["fr-CA"])
        player.play()
        let deadline = ContinuousClock.now + .seconds(6)
        repeat {
            if item.currentMediaSelection.selectedMediaOption(in: group) == expected,
               item.currentTime().seconds > 0, renderedText == "SOUS-TITRES DE LA BANDE-ANNONCE" { break }
            try await Task.sleep(for: .milliseconds(75))
        } while .now < deadline
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: group), expected)
        XCTAssertGreaterThan(item.currentTime().seconds, 0)
        XCTAssertEqual(renderedText, "SOUS-TITRES DE LA BANDE-ANNONCE")
        await NativeMediaBarPreviewOutput.selectCaptions(false, on: item)
        XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: group))
        XCTAssertTrue(player.currentItem === item)
    }

    func testMobileAndTVRespectFlutterLayoutEligibility() {
        let mobile = NativeMediaBarMode.allCases.filter { NativeMediaBarPreviewPolicy.supports($0, mobile: true) }
        let television = NativeMediaBarMode.allCases.filter { NativeMediaBarPreviewPolicy.supports($0, mobile: false) }
        XCTAssertEqual(mobile, [.moonfin, .gallery, .banner])
        XCTAssertEqual(television, [.moonfin, .makd, .gallery, .banner, .aya])
    }

    func testVisibleHomeContextRejectsDisappearanceBackgroundAndAccessibleAutoplay() {
        var policy = NativeMediaBarPreviewPolicy(visible: true, browsingHome: true, foreground: true,
                                                interactionPaused: false, reduceMotion: false, assistiveNavigation: false)
        XCTAssertTrue(policy.allowsPreview)
        for key in [\NativeMediaBarPreviewPolicy.visible, \.browsingHome, \.foreground] {
            policy[keyPath: key] = false
            XCTAssertFalse(policy.allowsPreview)
            policy[keyPath: key] = true
        }
        for key in [\NativeMediaBarPreviewPolicy.interactionPaused, \.reduceMotion, \.assistiveNavigation] {
            policy[keyPath: key] = true
            XCTAssertFalse(policy.allowsPreview)
            policy[keyPath: key] = false
        }
    }

    func testRevealArmsThreeSecondsAfterSelectionAndPreparationIsBounded() {
        XCTAssertEqual(NativeMediaBarPreviewPolicy.settleDelay, .milliseconds(500))
        XCTAssertEqual(NativeMediaBarPreviewPolicy.maxPreparation, .seconds(20))
        XCTAssertEqual(NativeMediaBarPreviewPolicy.waitBeforeReveal(elapsed: .milliseconds(500)), .milliseconds(2500))
        XCTAssertEqual(NativeMediaBarPreviewPolicy.waitBeforeReveal(elapsed: .seconds(4)), .zero)
    }

    func testTrailerCanNegotiateOnlyAsTheAuthorizedTrailerItem() throws {
        let session = ServerSession(baseURL: URL(string: "https://media.example")!, serverName: "Fixture", kind: .jellyfin,
                                    userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "test")
        let title = MediaItem(id: "film", name: "Film", type: "Movie")
        let invalid = MediaItem(id: "", name: "Invalid", type: "Trailer")
        let audio = MediaItem(id: "audio", name: "Audio Only", type: "Audio")
        let trailer = MediaItem(id: "trailer", name: "Film Trailer", type: "Trailer", runtimeTicks: 100_000_000)
        let request = try XCTUnwrap(NativeMediaBarPreviewRequest.make(title: title, localTrailers: [invalid, title, audio, trailer],
                                                                    session: session))
        XCTAssertEqual(request.itemID, "trailer")
        XCTAssertEqual(request.userID, "viewer")
        XCTAssertEqual(request.accountID, session.accountID)
        XCTAssertEqual(request.serverURL, session.baseURL)
        XCTAssertEqual(request.resumeTicks, 0)
        XCTAssertFalse(request.usesJellyfinEDL)
        XCTAssertFalse(request.supportsMediaSegments)
        XCTAssertNil(NativeMediaBarPreviewRequest.make(title: title, localTrailers: [invalid, title, audio], session: session))
    }
}
