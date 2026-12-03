import Foundation
import XCTest
@testable import MoonfinNative

final class CaptionAppearanceTests: XCTestCase {
    // test/playback/subtitle_style_test.dart
    func testStoredOffsetsAreClampedForRenderingAndPreservedWhenReading() throws {
        let legacy = CaptionAppearance(data: Data(#"{"verticalOffset":0.50,"textSize":120,"backgroundOpacity":2}"#.utf8))
        XCTAssertEqual(legacy.verticalOffset, 0.50)
        XCTAssertEqual(legacy.renderedOffset, 0.36)
        XCTAssertEqual(legacy.renderedTextSize, 48)
        XCTAssertEqual(legacy.renderedOpacity, 1)
        let saved = CaptionAppearance(data: legacy.data)
        XCTAssertEqual(saved.verticalOffset, 0.50)
    }

    func testPartialPreferencesUseReadableDefaultsAndResetRestoresThem() {
        let saved = CaptionAppearance(data: Data(#"{"foreground":"yellow","emphasis":true}"#.utf8))
        XCTAssertEqual(saved.foreground, .yellow)
        XCTAssertTrue(saved.emphasis)
        XCTAssertEqual(saved.renderedOpacity, CaptionAppearance().renderedOpacity)
        XCTAssertEqual(CaptionAppearance(data: Data("invalid".utf8)), CaptionAppearance())
    }
}
