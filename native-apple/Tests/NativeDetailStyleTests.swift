import Foundation
import XCTest
@testable import MoonfinNative

final class NativeDetailStyleTests: XCTestCase {
    func testSupportedFlutterStylesDriveDistinctVideoPresentation() {
        XCTAssertEqual(NativeDetailStyle.allCases.map(\.rawValue), ["nouveau", "minimalist", "stage"])
        XCTAssertEqual(NativeDetailStyle.nouveau.effective(for: "Movie"), .nouveau)
        XCTAssertEqual(NativeDetailStyle.stage.effective(for: "Series"), .stage)
        XCTAssertEqual(NativeDetailStyle.minimalist.effective(for: "Episode"), .minimalist)
        XCTAssertEqual(NativeDetailStyle.stage.effective(for: "Book"), .nouveau)
        XCTAssertEqual(NativeDetailStyle.minimalist.effective(for: "Photo"), .nouveau)
        XCTAssertEqual(NativeDetailStyle.stage.effective(for: "MusicAlbum"), .nouveau)
    }

    func testOnlyTheFirstAuthorizedProfileReceivesThePendingSetupChoice() {
        var preferences = NativeDetailStylePreferences(data: Data())
        preferences.set(.stage, for: nil)
        XCTAssertEqual(preferences.style(for: "other"), .nouveau)
        XCTAssertTrue(preferences.claimSetupChoice(for: "first"))
        XCTAssertFalse(preferences.claimSetupChoice(for: "other"))
        XCTAssertEqual(preferences.style(for: "first"), .stage)
        XCTAssertEqual(preferences.style(for: "other"), .nouveau)

        preferences.set(.minimalist, for: "other")
        let reopened = NativeDetailStylePreferences(data: preferences.data)
        XCTAssertEqual(reopened.style(for: "first"), .stage)
        XCTAssertEqual(reopened.style(for: "other"), .minimalist)
    }

    func testAnExistingProfileChoiceSurvivesASetupClaim() {
        var preferences = NativeDetailStylePreferences(data: Data("old".utf8))
        preferences.set(.minimalist, for: "first")
        preferences.set(.stage, for: nil)
        XCTAssertTrue(preferences.claimSetupChoice(for: "first"))
        XCTAssertEqual(preferences.style(for: "first"), .minimalist)
        XCTAssertFalse(preferences.claimSetupChoice(for: "other"))
        XCTAssertEqual(preferences.style(for: "other"), .nouveau)
    }
}
