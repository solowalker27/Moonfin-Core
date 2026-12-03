import XCTest
@testable import MoonfinNative

final class NativeHomeRowsStyleTests: XCTestCase {
    func testSetupOffersTheThreeHomeRowsModesFromFlutter() {
        XCTAssertEqual(NativeHomeRowsStyle.allCases.map(\.rawValue), ["v1", "v2", "carousel"])
    }

    func testClassicRetainsHorizontalArtworkAndModernUsesLargerPosterCards() {
        let classic = NativeHomeRowsStyle.classic.presentation(prefersWide: true, isAudio: false)
        let modern = NativeHomeRowsStyle.modern.presentation(prefersWide: true, isAudio: false)
        XCTAssertTrue(classic.wide)
        XCTAssertEqual(classic.widthScale, 1)
        XCTAssertFalse(classic.showsDetails)
        XCTAssertFalse(modern.wide)
        XCTAssertGreaterThan(modern.widthScale, classic.widthScale)
        XCTAssertFalse(modern.showsDetails)
        XCTAssertFalse(NativeHomeRowsStyle.classic.presentation(prefersWide: false, isAudio: false).wide)
    }

    func testCarouselUsesModernCardsWithDetailsExceptForAudioRows() {
        let carousel = NativeHomeRowsStyle.carousel.presentation(prefersWide: true, isAudio: false)
        XCTAssertFalse(carousel.wide)
        XCTAssertTrue(carousel.showsDetails)
        XCTAssertEqual(carousel.widthScale, NativeHomeRowsStyle.modern.presentation(prefersWide: true, isAudio: false).widthScale)
        XCTAssertFalse(NativeHomeRowsStyle.carousel.presentation(prefersWide: false, isAudio: true).showsDetails)
    }
}
