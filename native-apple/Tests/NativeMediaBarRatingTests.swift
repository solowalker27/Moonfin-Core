import XCTest
@testable import MoonfinNative

final class NativeMediaBarRatingTests: XCTestCase {
    func testPresentationPreferencesAreProfileScopedAndPreserveOtherMediaBarSettings() {
        let stored = Data(#"{"profiles":{"viewer":"gallery"},"sourcesByProfile":{"viewer":{"source":"recentlyAdded","libraryIDs":["movies"]}}}"#.utf8)
        var preferences = NativeMediaBarPreferences(data: stored)
        XCTAssertEqual(preferences.ratingPresentation(for: "viewer"), .init(showsLabels: true, showsBadges: true))
        preferences.setShowsReleaseBadges(false, for: "viewer")
        preferences.setRatingPresentation(.init(showsLabels: false, showsBadges: false), for: "viewer")
        let reopened = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(reopened.mode(for: "viewer"), .gallery)
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.source, .recentlyAdded)
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.libraryIDs, ["movies"])
        XCTAssertFalse(reopened.showsReleaseBadges(for: "viewer"))
        XCTAssertEqual(reopened.ratingPresentation(for: "viewer"), .init(showsLabels: false, showsBadges: false))
        XCTAssertEqual(reopened.ratingPresentation(for: "other"), .init(showsLabels: true, showsBadges: true))
    }

    func testCoreScoresAndPresentationSwitchesFollowFlutterModeEligibility() throws {
        let movie = try MediaItem.ratedFixture(community: 7.8, critic: 91)
        let slide = NativeMediaBarSlide.local(movie)
        XCTAssertEqual(NativeMediaBarMode.allCases.filter(\.supportsRatings), [.moonfin, .makd, .gallery, .banner])
        XCTAssertEqual(NativeMediaBarMode.allCases.filter(\.supportsRatingLabels), [.moonfin, .makd, .gallery])
        XCTAssertEqual(NativeMediaBarMode.allCases.filter(\.supportsRatingBadges), [.moonfin, .makd])

        let moonfin = try XCTUnwrap(NativeMediaBarRatingPresentation(slide: slide, mode: .moonfin, options: .init()))
        XCTAssertTrue(moonfin.showsLabels)
        XCTAssertTrue(moonfin.showsBadges)
        XCTAssertEqual(moonfin.scores.first(where: { $0.source == .community })?.value, 7.8)
        XCTAssertEqual(moonfin.scores.first(where: { $0.source == .critics })?.value, 91)
        let plain = try XCTUnwrap(NativeMediaBarRatingPresentation(slide: slide, mode: .moonfin,
            options: .init(showsLabels: false, showsBadges: false)))
        XCTAssertEqual(plain.accessibilityDescription(locale: Locale(identifier: "en_US")),
                       "Community Rating, 7.8 out of 10, Critic Rating, 91%")
        for mode in [.gallery, .banner] as [NativeMediaBarMode] {
            let score = try XCTUnwrap(NativeMediaBarRatingPresentation(slide: slide, mode: mode, options: .init()))
            XCTAssertFalse(score.showsBadges)
            XCTAssertEqual(score.showsLabels, mode == .gallery)
        }
        for mode in [.bookshelf, .aya, .off] as [NativeMediaBarMode] {
            XCTAssertNil(NativeMediaBarRatingPresentation(slide: slide, mode: mode, options: .init()))
        }
    }

    func testAbsentAndInvalidScoresStayHiddenWithoutSubstitutingChartAverages() throws {
        let invalid = try MediaItem.ratedFixture(community: 10.5, critic: -1)
        XCTAssertNil(NativeMediaBarRatingPresentation(slide: .local(invalid), mode: .moonfin, options: .init()))

        let chart = try XCTUnwrap(ExternalChartsClient.decode(Data(#"{"success":true,"items":[{"name":"Outside","type":"Movie","providerIds":{"tmdb":7},"rating":9.9,"backdropUrl":"/landscape.jpg"}]}"#.utf8)).first)
        let owned = try MediaItem.ratedFixture(community: 6.4, critic: 88)
        let mapped = try XCTUnwrap(NativeMediaBarSlide.fromChart(chart, owned: owned, fallbackBackdrop: nil))
        let outside = try XCTUnwrap(NativeMediaBarSlide.fromChart(chart, owned: nil, fallbackBackdrop: nil))
        XCTAssertEqual(NativeMediaBarRatingPresentation(slide: mapped, mode: .gallery, options: .init())?.scores.first(where: { $0.source == .community })?.value, 6.4)
        XCTAssertNil(NativeMediaBarRatingPresentation(slide: outside, mode: .gallery, options: .init()))
    }
}

private extension MediaItem {
    static func ratedFixture(community: Double, critic: Int) throws -> MediaItem {
        let data = Data("""
        {"Id":"fixture","Name":"Fixture","Type":"Movie","CommunityRating":\(community),"CriticRating":\(critic)}
        """.utf8)
        return try JSONDecoder().decode(MediaItem.self, from: data)
    }
}
