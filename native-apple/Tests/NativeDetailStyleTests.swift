import Foundation
import XCTest
@testable import MoonfinNative

final class NativeDetailStyleTests: XCTestCase {
    func testSupportedFlutterStylesDriveDistinctVideoPresentation() {
        XCTAssertEqual(NativeDetailStyle.allCases.map(\.rawValue), ["classic", "modern", "nouveau", "minimalist", "stage", "premiere", "frost"])
        XCTAssertEqual(NativeDetailStyle.classic.effective(for: "Movie"), .classic)
        XCTAssertEqual(NativeDetailStyle.premiere.effective(for: "Series"), .premiere)
        XCTAssertEqual(NativeDetailStyle.modern.effective(for: "Series"), .modern)
        XCTAssertEqual(NativeDetailStyle.frost.effective(for: "Season"), .frost)
        XCTAssertEqual(NativeDetailStyle.nouveau.effective(for: "Movie"), .nouveau)
        XCTAssertEqual(NativeDetailStyle.stage.effective(for: "Series"), .stage)
        XCTAssertEqual(NativeDetailStyle.minimalist.effective(for: "Episode"), .minimalist)
        XCTAssertEqual(NativeDetailStyle.stage.effective(for: "Book"), .nouveau)
        XCTAssertEqual(NativeDetailStyle.minimalist.effective(for: "Photo"), .nouveau)
        XCTAssertEqual(NativeDetailStyle.stage.effective(for: "MusicAlbum"), .nouveau)
        XCTAssertEqual(NativeDetailStyle.premiere.effective(for: "Photo"), .nouveau)
        XCTAssertEqual(NativeDetailStyle.frost.effective(for: "Photo"), .nouveau)
    }

    func testModernAndFrostChoicesRoundTripIndependentlyForTwoProfiles() {
        var preferences = NativeDetailStylePreferences(data: Data())
        preferences.set(.modern, for: "first-server/alex")
        preferences.set(.frost, for: "second-server/alex")
        let reopened = NativeDetailStylePreferences(data: preferences.data)
        XCTAssertEqual(reopened.style(for: "first-server/alex"), .modern)
        XCTAssertEqual(reopened.style(for: "second-server/alex"), .frost)
        XCTAssertEqual(reopened.style(for: "first-server/guest"), .nouveau)
    }

    func testPremiereFitsTheFirstScreenOnLandscapeAndUsesAProportionalPortraitBackdrop() {
        XCTAssertEqual(NativeDetailStyle.premiereHeroHeight(for: CGSize(width: 390, height: 780), fillsViewport: false), 483.6, accuracy: 0.01)
        XCTAssertEqual(NativeDetailStyle.premiereHeroHeight(for: CGSize(width: 1_024, height: 1_280), fillsViewport: false), 640)
        XCTAssertEqual(NativeDetailStyle.premiereHeroHeight(for: CGSize(width: 1_180, height: 820), fillsViewport: true), 820)
        XCTAssertEqual(NativeDetailStyle.premiereHeroHeight(for: CGSize(width: 310, height: 520), fillsViewport: false), 360)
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
