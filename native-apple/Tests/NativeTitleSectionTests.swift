import XCTest
@testable import MoonfinNative

final class NativeTitleSectionTests: XCTestCase {
    // Flutter modern_details_stable_tabs_test.dart reserves episode destinations before content loads.
    func testSeriesAndSeasonReserveTheirVideoSectionsBeforeNetworkContent() {
        XCTAssertEqual(NativeTitleSection.available(for: .modern, itemType: "Series", loaded: [],
            allowsExpandedInformation: true), [.seasons, .episodes])
        XCTAssertEqual(NativeTitleSection.available(for: .modern, itemType: "Season", loaded: [],
            allowsExpandedInformation: true), [.episodes])
        XCTAssertEqual(NativeTitleSection.available(for: .frost, itemType: "Series", loaded: [],
            allowsExpandedInformation: true), [.overview, .episodes, .details])
    }

    func testTabsKeepTheSelectedSectionWhenEarlierSectionsArrive() {
        var selection = NativeTitleSectionSelection()
        let initial = NativeTitleSection.available(for: .modern, itemType: "Movie", loaded: [.extras],
            allowsExpandedInformation: true)
        selection.update(initial)
        XCTAssertEqual(selection.selected, .extras)

        let fetched = NativeTitleSection.available(for: .modern, itemType: "Movie", loaded: [.cast, .extras, .related],
            allowsExpandedInformation: true)
        XCTAssertEqual(fetched, [.cast, .extras, .related])
        selection.update(fetched)
        XCTAssertEqual(selection.selected, .extras)
    }

    func testSelectionReturnsToTheFirstVisibleSectionWhenTheSelectedSectionDisappears() {
        var selection = NativeTitleSectionSelection()
        selection.update([.overview, .extras, .details])
        selection.select(.extras)
        XCTAssertEqual(selection.selected, .extras)
        selection.update([.overview, .details])
        XCTAssertEqual(selection.selected, .overview)
        selection.update([.overview, .extras, .details])
        XCTAssertEqual(selection.selected, .overview)
        selection.update([])
        XCTAssertNil(selection.selected)
    }

    func testRestrictedDetailsKeepSeasonNavigationAndHideProviderSections() {
        let loaded: Set<NativeTitleSection> = [.cast, .trailers, .extras, .related, .reviews, .details]
        XCTAssertEqual(NativeTitleSection.available(for: .frost, itemType: "Series", loaded: loaded,
            allowsExpandedInformation: false), [.overview, .episodes])
        XCTAssertEqual(NativeTitleSection.available(for: .modern, itemType: "Movie", loaded: loaded,
            allowsExpandedInformation: false), [])
    }

    func testSpotlightOnlyOffersCardsWithAvailableContentAndRetainsPermittedSeasons() {
        XCTAssertEqual(NativeTitleSection.available(for: .spotlight, itemType: "Series", loaded: [],
            allowsExpandedInformation: true), [])
        let sections: Set<NativeTitleSection> = [.seasons, .cast, .extras, .related]
        XCTAssertEqual(NativeTitleSection.available(for: .spotlight, itemType: "Series", loaded: sections,
            allowsExpandedInformation: true), [.seasons, .cast, .extras, .related])
        XCTAssertEqual(NativeTitleSection.available(for: .spotlight, itemType: "Series", loaded: sections,
            allowsExpandedInformation: false), [.seasons])
    }

    func testFullDetailsFromQuickLookKeepCollectionMembersNavigable() {
        XCTAssertEqual(NativeTitleSection.available(for: .modern, itemType: "BoxSet", loaded: [],
            allowsExpandedInformation: true), [.items])
        XCTAssertEqual(NativeTitleSection.available(for: .spotlight, itemType: "BoxSet", loaded: [.items, .cast],
            allowsExpandedInformation: true), [.items, .cast])
    }
}
