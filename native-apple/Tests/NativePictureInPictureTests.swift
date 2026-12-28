import AVKit
import XCTest
@testable import MoonfinNative

#if os(iOS)
final class NativePictureInPictureTests: XCTestCase {
    @MainActor
    func testRecordsThePublicSystemPictureInPictureCapability() {
        let supported = AVPictureInPictureController.isPictureInPictureSupported()
        let layer = AVPlayerLayer(player: AVPlayer())
        XCTAssertEqual(AVPictureInPictureController(playerLayer: layer) != nil, supported)
        let capability = XCTAttachment(string: "AVKit isPictureInPictureSupported returned \(supported).")
        capability.name = "Public AVKit Picture in Picture capability"
        capability.lifetime = .keepAlways
        add(capability)
    }

    @MainActor
    func testPictureDoubleTapRecognizerIsOptInAndLeavesUIKitControlTouchesIntact() throws {
        let coordinator = NativePictureInPictureSurface.Coordinator()
        let view = UIView()
        coordinator.observeInteraction(in: view)
        let doubleTap = try XCTUnwrap(view.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }
            .first { $0.numberOfTapsRequired == 2 })
        XCTAssertFalse(doubleTap.isEnabled)
        XCTAssertFalse(doubleTap.cancelsTouchesInView)
        XCTAssertFalse(doubleTap.delaysTouchesBegan)
        XCTAssertFalse(doubleTap.delaysTouchesEnded)
        coordinator.allowsVideoDoubleTap = true
        XCTAssertTrue(doubleTap.isEnabled)
        coordinator.allowsVideoDoubleTap = false
        XCTAssertFalse(doubleTap.isEnabled)
    }

    @MainActor
    func testVideoSurfaceUsesTheSameAVPlayerAndEnablesManualPictureInPicture() {
        let player = AVPlayer()
        let surface = NativePictureInPictureSurface(player: player)
        let controller = surface.makeController()

        XCTAssertTrue(controller.player === player)
        XCTAssertTrue(controller.allowsPictureInPicturePlayback)
        XCTAssertFalse(controller.canStartPictureInPictureAutomaticallyFromInline)
        XCTAssertTrue(controller.showsPlaybackControls)
    }

    @MainActor
    func testPrimaryInlineVideoUpdatesAutomaticPictureInPictureWithoutReplacingThePlayer() {
        let player = AVPlayer()
        var surface = NativePictureInPictureSurface(player: player, allowsAutomaticPictureInPicture: true)
        let controller = surface.makeController()

        XCTAssertTrue(controller.canStartPictureInPictureAutomaticallyFromInline)
        surface.allowsAutomaticPictureInPicture = false
        surface.updateController(controller)
        XCTAssertFalse(controller.canStartPictureInPictureAutomaticallyFromInline)
        XCTAssertTrue(controller.allowsPictureInPicturePlayback)
        XCTAssertTrue(controller.player === player)

        surface.allowsAutomaticPictureInPicture = true
        surface.updateController(controller)
        XCTAssertTrue(controller.canStartPictureInPictureAutomaticallyFromInline)
        XCTAssertTrue(controller.player === player)
    }

    @MainActor
    func testAudioAndSynchronizedVideoKeepTheirExistingPlaybackSurface() {
        XCTAssertFalse(NativePictureInPictureSurface.isEligible(isAudio: true, synchronized: false))
        XCTAssertFalse(NativePictureInPictureSurface.isEligible(isAudio: false, synchronized: true))
        XCTAssertTrue(NativePictureInPictureSurface.isEligible(isAudio: false, synchronized: false))
    }
}
#endif
