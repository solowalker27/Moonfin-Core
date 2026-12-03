import Foundation
import SwiftUI
import XCTest
@testable import MoonfinNative

final class ComicControlsTests: XCTestCase {
    // The Flutter comic reader uses the outer 30 percent on each side to turn
    // a page. The center toggles its reading controls, as do taps when zoomed.
    func testTouchZonesRespectDirectionAndLeaveZoomedPagesInPlace() {
        XCTAssertEqual(ComicReadingAction.tap(x: 29, width: 100, rightToLeft: false, zoom: 1), .previousPage)
        XCTAssertEqual(ComicReadingAction.tap(x: 71, width: 100, rightToLeft: false, zoom: 1), .nextPage)
        XCTAssertEqual(ComicReadingAction.tap(x: 29, width: 100, rightToLeft: true, zoom: 1), .nextPage)
        XCTAssertEqual(ComicReadingAction.tap(x: 71, width: 100, rightToLeft: true, zoom: 1), .previousPage)
        for boundary in [30.0, 50.0, 70.0] {
            XCTAssertEqual(ComicReadingAction.tap(x: boundary, width: 100, rightToLeft: false, zoom: 1), .toggleControls)
        }
        XCTAssertEqual(ComicReadingAction.tap(x: 8, width: 100, rightToLeft: false, zoom: 1.5), .toggleControls)
    }

    // In the Flutter remote regression, the page can turn with bars hidden,
    // and Back hides the bars before the reader handles a second Back.
    func testDirectionalInputCanTurnWhileControlsAreHidden() {
        XCTAssertEqual(ComicReadingAction.key(.rightArrow, rightToLeft: false, controlsVisible: false), .nextPage)
        XCTAssertEqual(ComicReadingAction.key(.rightArrow, rightToLeft: true, controlsVisible: false), .previousPage)
        XCTAssertEqual(ComicReadingAction.key(.leftArrow, rightToLeft: true, controlsVisible: false), .nextPage)
        XCTAssertEqual(ComicReadingAction.key(.pageDown, rightToLeft: true, controlsVisible: false), .nextPage)
        XCTAssertEqual(ComicReadingAction.key(.return, rightToLeft: false, controlsVisible: false), .toggleControls)
        XCTAssertEqual(ComicReadingAction.key(.escape, rightToLeft: false, controlsVisible: true), .toggleControls)
        XCTAssertNil(ComicReadingAction.key(.escape, rightToLeft: false, controlsVisible: false))
        XCTAssertNil(ComicReadingAction.key("v", rightToLeft: false, controlsVisible: false))
    }

    func testControlsHideAfterInactivityAndManualToggleWorksWithAutoHideDisabled() throws {
        let start = ContinuousClock.now
        var controls = ComicControlsVisibility(now: start)
        XCTAssertFalse(controls.hideIfIdle(at: start + .seconds(3), autoHide: true, heldOpen: false))
        XCTAssertTrue(controls.isVisible)
        XCTAssertTrue(controls.hideIfIdle(at: start + .seconds(4), autoHide: true, heldOpen: false))
        XCTAssertFalse(controls.isVisible)
        controls.toggle(at: start + .seconds(5))
        XCTAssertFalse(controls.hideIfIdle(at: start + .seconds(30), autoHide: false, heldOpen: false))
        XCTAssertTrue(controls.isVisible)
        controls.toggle(at: start + .seconds(31))
        XCTAssertFalse(controls.isVisible)
    }

    func testContentsAndRecentActivityKeepControlsReachable() throws {
        let start = ContinuousClock.now
        var controls = ComicControlsVisibility(now: start)
        XCTAssertNil(controls.deadline(autoHide: true, heldOpen: true))
        XCTAssertFalse(controls.hideIfIdle(at: start + .seconds(20), autoHide: true, heldOpen: true))
        controls.registerActivity(at: start + .seconds(20))
        XCTAssertEqual(controls.deadline(autoHide: true, heldOpen: false), start + .seconds(24))
        XCTAssertFalse(controls.hideIfIdle(at: start + .seconds(22), autoHide: true, heldOpen: false))
        XCTAssertTrue(controls.hideIfIdle(at: start + .seconds(24), autoHide: true, heldOpen: false))
    }
}
