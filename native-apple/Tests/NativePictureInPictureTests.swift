import AVKit
import XCTest
@testable import MoonfinNative

#if os(iOS)
final class NativePictureInPictureTests: XCTestCase {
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
    func testAudioAndSynchronizedVideoKeepTheirExistingPlaybackSurface() {
        XCTAssertFalse(NativePictureInPictureSurface.isEligible(isAudio: true, synchronized: false))
        XCTAssertFalse(NativePictureInPictureSurface.isEligible(isAudio: false, synchronized: true))
        XCTAssertTrue(NativePictureInPictureSurface.isEligible(isAudio: false, synchronized: false))
    }
}
#endif
