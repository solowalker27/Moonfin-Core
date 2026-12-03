import AVFoundation
import XCTest
@testable import MoonfinNative

#if os(iOS)
final class NativePictureInPictureTests: XCTestCase {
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
