import AVKit
import XCTest
@testable import MoonfinNative

#if os(iOS)
final class PlaybackVideoFitTests: XCTestCase {
    // lib/preference/preference_constants.dart and lib/data/services/synced_fields.dart
    func testFitUsesTheFlutterModeNamesAndDefaultsIndependentlyPerProfile() throws {
        XCTAssertEqual(PlaybackVideoFit.allCases.map(\.rawValue), ["fit", "autoCrop", "stretch"])
        var preferences = PlaybackVideoFitPreferences()
        XCTAssertEqual(preferences.mode(for: "server-one#viewer"), .fit)
        preferences.set(.zoomToFill, for: "server-one#viewer")
        preferences.set(.stretch, for: "server-two#viewer")
        let restored = PlaybackVideoFitPreferences(data: preferences.data)
        XCTAssertEqual(restored.mode(for: "server-one#viewer"), .zoomToFill)
        XCTAssertEqual(restored.mode(for: "server-two#viewer"), .stretch)
        XCTAssertEqual(restored.mode(for: "server-one#guest"), .fit)

        let legacy = PlaybackVideoFitPreferences(data: Data(#"{"older":"other","kept":"autoCrop"}"#.utf8))
        XCTAssertEqual(legacy.mode(for: "older"), .fit)
        XCTAssertEqual(legacy.mode(for: "kept"), .zoomToFill)
    }

    func testAppleTVVideoZoomCyclesThePinnedNativeModes() {
        XCTAssertEqual(PlaybackVideoFit.fit.next, .zoomToFill)
        XCTAssertEqual(PlaybackVideoFit.zoomToFill.next, .stretch)
        XCTAssertEqual(PlaybackVideoFit.stretch.next, .fit)
        XCTAssertEqual(PlaybackVideoFit.fit.gravity, .resizeAspect)
        XCTAssertEqual(PlaybackVideoFit.zoomToFill.gravity, .resizeAspectFill)
        XCTAssertEqual(PlaybackVideoFit.stretch.gravity, .resize)
    }

    func testPlayerZoomSettingIsScopedToAnAuthorizedAppleTVJellyfinProfile() {
        let revision = UUID()
        let appleTV = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .tv)
        let otherServer = SettingsSearchIndex.Scope(profileRevision: revision, kind: .plex, platform: .tv)
        let phone = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, platform: .mobile)
        let kidsMode = SettingsSearchIndex.Scope(profileRevision: revision, kind: .jellyfin, kidsMode: true, platform: .tv)
        XCTAssertTrue(appleTV.permits(.playerZoomMode))
        XCTAssertFalse(otherServer.permits(.playerZoomMode))
        XCTAssertFalse(phone.permits(.playerZoomMode))
        XCTAssertFalse(kidsMode.permits(.playerZoomMode))
    }

    func testFitAppliesToTheOrdinaryNativeVideoSurface() {
        XCTAssertTrue(PlaybackVideoFit.isAvailable(isAudio: false, isLive: false, synchronized: false))
        XCTAssertFalse(PlaybackVideoFit.isAvailable(isAudio: true, isLive: false, synchronized: false))
        XCTAssertFalse(PlaybackVideoFit.isAvailable(isAudio: false, isLive: true, synchronized: false))
        XCTAssertFalse(PlaybackVideoFit.isAvailable(isAudio: false, isLive: false, synchronized: true))
    }

    @MainActor
    func testTheInitialControllerAppliesSavedFitWhenItsFirstItemBecomesReady() async throws {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4")
            ?? Bundle(for: Self.self).url(forResource: "Demo", withExtension: "mp4"))
        let player = AVPlayer()
        let surface = NativePictureInPictureSurface(player: player, videoFit: .stretch)
        let coordinator = surface.makeCoordinator()
        let controller = surface.makeController(coordinator: coordinator)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.isHidden = false
        defer {
            player.pause()
            window.isHidden = true
        }
        XCTAssertNil(player.currentItem)

        let item = AVPlayerItem(url: media)
        player.replaceCurrentItem(with: item)
        player.play()
        try await wait { controller.isReadyForDisplay && controller.videoGravity == .resize }
        XCTAssertTrue(controller.player === player)
        XCTAssertTrue(controller.player?.currentItem === item)
        XCTAssertTrue(controller.allowsPictureInPicturePlayback)
    }

    @MainActor
    func testChangingFitUpdatesTheMountedControllerWithoutReplacingThePlayingItem() async throws {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4")
            ?? Bundle(for: Self.self).url(forResource: "Demo", withExtension: "mp4"))
        let item = AVPlayerItem(url: media)
        let player = AVPlayer(playerItem: item)
        let surface = NativePictureInPictureSurface(player: player, videoFit: .fit)
        let controller = surface.makeController()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        controller.loadViewIfNeeded()
        XCTAssertEqual(controller.videoGravity, .resizeAspect)

        player.play()
        defer { player.pause() }
        try await wait { player.timeControlStatus == .playing && player.currentTime().seconds > 0.1 }
        let initialPosition = player.currentTime().seconds
        let modes: [(PlaybackVideoFit, AVLayerVideoGravity)] = [
            (.zoomToFill, .resizeAspectFill),
            (.stretch, .resize),
            (.fit, .resizeAspect),
        ]
        for (fit, gravity) in modes {
            NativePictureInPictureSurface(player: player, videoFit: fit).updateController(controller)
            try await wait { controller.videoGravity == gravity }
            XCTAssertTrue(controller.player === player)
            XCTAssertTrue(controller.player?.currentItem === item)
            XCTAssertEqual(player.timeControlStatus, .playing)
            XCTAssertTrue(controller.allowsPictureInPicturePlayback)
        }
        try await wait { player.currentTime().seconds > initialPosition + 0.1 }
    }

    @MainActor
    private func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        throw PlaybackFailure("The video did not reach the expected playback state.")
    }
}
#endif
