import Foundation
import XCTest
@testable import MoonfinNative

final class ReleaseCalendarAvailabilityTests: XCTestCase {
    // lib/data/services/plugin_sync_service.dart
    func testCalendarCapabilityIsIndependentOfSeerrAndUsesProviderCasing() throws {
        XCTAssertTrue(try capability(#"{"installed":true,"calendarAvailable":true,"seerrEnabled":false}"#).isAvailable)
        XCTAssertTrue(try capability(#"{"Installed":true,"CalendarAvailable":true,"SeerrEnabled":false}"#).isAvailable)
        XCTAssertFalse(try capability(#"{"installed":true,"calendarAvailable":false,"seerrEnabled":true}"#).isAvailable)
        XCTAssertFalse(try capability(#"{"installed":true,"seerrEnabled":true}"#).isAvailable)
    }

    func testUnavailablePluginOverridesCalendarAndRemindersRequireTheirOwnCapability() throws {
        XCTAssertFalse(try capability(#"{"installed":false,"calendarAvailable":true}"#).isAvailable)
        XCTAssertFalse(try capability(#"{"settingsSyncEnabled":false,"calendarAvailable":true}"#).isAvailable)
        XCTAssertFalse(try capability(#"{"calendarAvailable":true}"#).supportsReminders)
        XCTAssertFalse(try capability(#"{"calendarAvailable":false,"calendarReminders":true}"#).supportsReminders)
        XCTAssertTrue(try capability(#"{"CalendarAvailable":true,"CalendarReminders":true}"#).supportsReminders)
    }

    func testOneAuthenticatedProbeAlsoCarriesTheCountdownWindow() throws {
        let status = try capability(#"{"calendarAvailable":true,"CalendarDaysBack":7,"calendarDaysAhead":33}"#)
        XCTAssertEqual(status.countdown, ReleaseCalendarCountdownConfiguration(daysBack: 7, daysAhead: 33))
    }

    private func capability(_ json: String) throws -> ReleaseCalendarAvailability {
        try JSONDecoder().decode(ReleaseCalendarAvailability.self, from: Data(json.utf8))
    }
}
