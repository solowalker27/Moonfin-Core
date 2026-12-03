import Foundation
import XCTest
@testable import MoonfinNative

final class AdministrationTaskExecutionTests: XCTestCase {
    // Translates the last-execution card's timestamps, duration, status, and error message.
    func testFailedTaskExposesFullLastExecution() throws {
        let execution = try decode(#"{"Id":"cleanup","Name":"Clean Up","State":"Idle","LastExecutionResult":{"StartTimeUtc":"2026-10-01T00:00:00.125Z","EndTimeUtc":"2026-10-01T00:05:02.125Z","Status":"Failed","ErrorMessage":"A media path was unavailable."}}"#)
        XCTAssertEqual(execution.lastStatus, "Failed")
        XCTAssertEqual(execution.lastStarted, Date(timeIntervalSince1970: 1_790_812_800.125))
        XCTAssertEqual(execution.lastEnded, Date(timeIntervalSince1970: 1_790_813_102.125))
        XCTAssertEqual(execution.lastDuration, .seconds(302))
        XCTAssertEqual(execution.lastError, "A media path was unavailable.")
    }

    func testPartialHistoryRetainsAvailableFieldsAndDoesNotCreateAnInvalidDuration() throws {
        let partial = try decode(#"{"Id":"scan","Name":"Scan","LastExecutionResult":{"EndTimeUtc":"2026-10-01T00:00:02Z","ErrorMessage":"   "}}"#)
        XCTAssertEqual(partial.lastStatus, "Completed")
        XCTAssertNotNil(partial.lastEnded)
        XCTAssertNil(partial.lastStarted)
        XCTAssertNil(partial.lastDuration)
        XCTAssertNil(partial.lastError)

        let reversed = try decode(#"{"Id":"scan","Name":"Scan","LastExecutionResult":{"StartTimeUtc":"2026-10-01T00:00:05Z","EndTimeUtc":"2026-10-01T00:00:02Z","Status":"Aborted"}}"#)
        XCTAssertEqual(reversed.lastStatus, "Aborted")
        XCTAssertNil(reversed.lastDuration)
    }

    func testNeverRunDoesNotShowAnInventedExecution() throws {
        let untouched = try decode(#"{"Id":"scan","Name":"Scan","State":"Idle"}"#)
        XCTAssertNil(untouched.lastStatus)
        XCTAssertNil(untouched.lastStarted)
        XCTAssertNil(untouched.lastEnded)
        XCTAssertNil(untouched.lastDuration)
        XCTAssertNil(untouched.lastError)
    }

    private func decode(_ json: String) throws -> AdministrationTask {
        try JSONDecoder().decode(AdministrationTask.self, from: Data(json.utf8))
    }
}
