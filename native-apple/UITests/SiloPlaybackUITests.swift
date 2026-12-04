import XCTest

#if os(iOS)
final class SiloPlaybackUITests: XCTestCase {
    @MainActor
    func testSignsInWithHouseholdPINAndPlaysFromTheLibrary() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let input = environment["MOONFIN_SILO_FIXTURE_URL"], let address = URL(string: input) else {
            throw XCTSkip("Run this opt-in test with the local Silo fixture server.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()

        if app.buttons["setup.continue"].exists { tap(app.buttons["setup.continue"]) }
        tap(app.descendants(matching: .any)["login.silo"].firstMatch)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        XCTAssertTrue(app.staticTexts["A short native playback fixture."].waitForExistence(timeout: 10))
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.otherElements["silo.playback"].firstMatch.waitForExistence(timeout: 10) ||
                      app.buttons["silo.playback.close"].waitForExistence(timeout: 5))

        let fixture = address.appendingPathComponent("fixture/playback")
        var readMedia = false
        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let result = try JSONDecoder().decode(Receipt.self, from: data)
            if result.mediaRequests > 0 {
                readMedia = true
                break
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTAssertTrue(readMedia, "AVPlayer should read the signed media URL over HTTP.")
        try await Task.sleep(for: .seconds(2))
        tap(app.descendants(matching: .any)["silo.playback.quality"].firstMatch)
        tap(app.buttons["4 Mbps"])
        var switched = false
        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let result = try JSONDecoder().decode(Receipt.self, from: data)
            if result.replannedMediaRequests > 0 {
                XCTAssertEqual(result.qualityCap, 4_000)
                XCTAssertGreaterThan(result.replanPosition ?? 0, 0)
                switched = true
                break
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTAssertTrue(switched, "The player should read the replacement stream after replanning.")
        tap(app.buttons["silo.playback.close"])

        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let result = try JSONDecoder().decode(Receipt.self, from: data)
            if let position = result.position {
                XCTAssertGreaterThan(position, 0)
                return
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTFail("The server should receive a final playback sample.")
    }

    @MainActor
    func testDeviceCodeShowsApprovalPageAndOpensHouseholdProfiles() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_FIXTURE_URL"],
              let address = URL(string: input) else {
            throw XCTSkip("Run this opt-in test with the local Silo fixture server.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()

        if app.buttons["setup.continue"].exists { tap(app.buttons["setup.continue"]) }
        tap(app.descendants(matching: .any)["login.silo"].firstMatch)
        type(address.absoluteString, into: app.textFields["silo.address"])
        tap(app.buttons["silo.deviceSignIn"])
        let code = app.staticTexts["silo.deviceCode"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        XCTAssertEqual(code.label, "4821-7730")
        XCTAssertTrue(app.descendants(matching: .any)["silo.deviceCode.link"].firstMatch.exists)

        var approval = URLRequest(url: address.appendingPathComponent("fixture/approve-device"))
        approval.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: approval)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        XCTAssertTrue(app.buttons["silo.profile.fixture-family"].waitForExistence(timeout: 15))
        XCTAssertFalse(code.exists)
    }

    @MainActor
    func testSelectsSiloSidecarsOnTheSourceClockAndAcrossPlansAndProfiles() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_FIXTURE_URL"],
              let address = URL(string: input) else {
            throw XCTSkip("Run this opt-in test with the local Silo subtitle fixture.")
        }
        let fixture = address.appendingPathComponent("fixture/playback")
        func receipt() async throws -> SubtitleReceipt {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let counters = try JSONDecoder().decode(SubtitleReceipt.self, from: data)
            guard counters.subtitleFixture else { throw XCTSkip("Run the fixture with --subtitles.") }
            return counters
        }
        let initial = try await receipt()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()

        if app.buttons["setup.continue"].exists { tap(app.buttons["setup.continue"]) }
        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<12 {
            if connect.exists && connect.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])

        func play() {
            tap(app.buttons["silo.library.1"])
            tap(app.buttons["silo.title.movie-fixture"])
            tap(app.buttons["silo.play"])
            XCTAssertTrue(app.buttons["silo.playback.close"].waitForExistence(timeout: 10))
        }
        let menu = app.descendants(matching: .any)["silo.playback.subtitles"].firstMatch
        func selectFamilyCaption() {
            tap(menu)
            XCTAssertFalse(app.buttons["Bitmap sidecar"].exists)
            XCTAssertFalse(app.buttons["Other file"].exists)
            XCTAssertFalse(app.buttons["Built-in caption"].exists)
            tap(app.buttons["English (external)"])
        }
        play()
        selectFamilyCaption()
        XCTAssertTrue(app.staticTexts["Family sidecar cue"].waitForExistence(timeout: 10))
        let selected = try await receipt()
        XCTAssertGreaterThan(selected.mediaRequests, 0)
        XCTAssertEqual(Array(selected.subtitleRequests.dropFirst(initial.subtitleRequests.count)), ["family-1"])
        XCTAssertEqual(Array(selected.startFiles.dropFirst(initial.startFiles.count)), ["fixture-file"])
        XCTAssertEqual(selected.replannedMediaRequests, 0)
        XCTAssertEqual(selected.rejectedSubtitleRequests, initial.rejectedSubtitleRequests)

        tap(app.descendants(matching: .any)["silo.playback.quality"].firstMatch)
        tap(app.buttons["4 Mbps"])
        XCTAssertTrue(app.staticTexts["Family replacement cue"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Family sidecar cue"].exists)
        let replaced = try await receipt()
        XCTAssertEqual(Array(replaced.subtitleRequests.dropFirst(initial.subtitleRequests.count)), ["family-1", "family-2"])
        XCTAssertEqual(Array(replaced.startFiles.dropFirst(initial.startFiles.count)), ["fixture-file"])
        XCTAssertGreaterThan(replaced.replannedMediaRequests, 0)

        tap(menu)
        tap(app.buttons["Off"])
        XCTAssertFalse(app.staticTexts["Family replacement cue"].exists)
        tap(app.buttons["silo.playback.close"])
        tap(app.navigationBars["Fixture Movie"].buttons["BackButton"])
        tap(app.navigationBars["Movies"].buttons["BackButton"])
        tap(app.descendants(matching: .any)["silo.accountMenu"].firstMatch)
        tap(app.buttons["Switch Profile"])
        tap(app.buttons["silo.profile.fixture-open"])

        play()
        XCTAssertFalse(app.staticTexts["Family replacement cue"].exists)
        tap(menu)
        XCTAssertFalse(app.buttons["English (external)"].exists)
        tap(app.buttons["French (external)"])
        XCTAssertTrue(app.staticTexts["Open profile cue"].waitForExistence(timeout: 10))
        let switched = try await receipt()
        XCTAssertEqual(Array(switched.subtitleRequests.dropFirst(initial.subtitleRequests.count)), ["family-1", "family-2", "open-1"])
        XCTAssertEqual(Array(switched.startFiles.dropFirst(initial.startFiles.count)), ["fixture-file", "fixture-open-file"])
        XCTAssertEqual(switched.rejectedSubtitleRequests, initial.rejectedSubtitleRequests)
        tap(app.buttons["silo.playback.close"])
    }

    @MainActor
    func testDownloadsRemoteSiloCaptionForTheEffectiveFileAndActivatesItDuringPlayback() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_FIXTURE_URL"],
              let address = URL(string: input) else {
            throw XCTSkip("Run this opt-in test with the local Silo remote subtitle fixture.")
        }
        let fixture = address.appendingPathComponent("fixture/playback")
        func receipt() async throws -> RemoteSubtitleReceipt {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let counters = try JSONDecoder().decode(RemoteSubtitleReceipt.self, from: data)
            guard counters.remoteFixture else { throw XCTSkip("Run with --remote-subtitles.") }
            return counters
        }
        let before = try await receipt()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()

        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<22 {
            if connect.exists && connect.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        let save = app.sheets["Save Password?"].buttons["Not Now"]
        if save.exists { save.tap() }
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForExistence(timeout: 10))
        let menu = app.descendants(matching: .any)["silo.playback.subtitles"].firstMatch
        tap(menu)
        tap(app.buttons["Download Subtitles"])
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Other provider")).firstMatch.waitForExistence(timeout: 10))
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Fixture English Online")).firstMatch)
        XCTAssertTrue(app.staticTexts["Downloaded Silo cue"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["Incorrect Silo cue"].exists)

        let after = try await receipt()
        XCTAssertEqual(after.remoteSearches - before.remoteSearches, 1)
        XCTAssertEqual(after.remoteDownloads - before.remoteDownloads, 1)
        XCTAssertEqual(after.remoteListings, 2)
        XCTAssertEqual(after.remoteReplans, 1)
        XCTAssertGreaterThan(after.remoteReplanPosition ?? 0, 21)
        XCTAssertGreaterThan(after.mediaRequests, 0)
        XCTAssertEqual(after.replannedMediaRequests, 0)
        XCTAssertEqual(Array(after.startFiles.dropFirst(before.startFiles.count)), ["fixture-file"])
        XCTAssertEqual(Array(after.subtitleRequests.dropFirst(before.subtitleRequests.count)), ["saved-59"])
        tap(menu)
        tap(app.buttons["Off"])
        XCTAssertFalse(app.staticTexts["Downloaded Silo cue"].exists)
        tap(app.buttons["silo.playback.close"])
    }

    @MainActor
    func testReplansSiloEmbeddedCaptionsAndOffOnTheCurrentHLSClock() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_EMBEDDED_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo embedded subtitle fixture.")
        }
        let fixture = address.appendingPathComponent("fixture/embedded")
        func receipt() async throws -> EmbeddedSubtitleReceipt {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            return try JSONDecoder().decode(EmbeddedSubtitleReceipt.self, from: data)
        }
        let before = try await receipt()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let connect = app.descendants(matching: .any)["login.silo"].firstMatch
        for _ in 0..<22 {
            if connect.exists && connect.isHittable { break }
            app.swipeUp(velocity: .fast)
        }
        tap(connect)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        let save = app.sheets["Save Password?"].buttons["Not Now"]
        if save.exists { save.tap() }
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.buttons["silo.playback.close"].waitForExistence(timeout: 10))

        let menu = app.descendants(matching: .any)["silo.playback.subtitles"].firstMatch
        tap(menu)
        XCTAssertFalse(app.buttons["Wrong-file track"].exists)
        XCTAssertFalse(app.buttons["Unsupported bitmap"].exists)
        let original = try await receipt()
        XCTAssertEqual(original.mediaRevisions, [0])
        XCTAssertTrue(original.subtitleRequests.isEmpty)
        tap(app.buttons["Embedded English"])
        XCTAssertTrue(app.staticTexts["English extracted cue"].waitForExistence(timeout: 16))
        XCTAssertFalse(app.staticTexts["French extracted cue"].exists)
        tap(menu)
        tap(app.buttons["Embedded French"])
        XCTAssertTrue(app.staticTexts["French extracted cue"].waitForExistence(timeout: 16))
        XCTAssertFalse(app.staticTexts["English extracted cue"].exists)
        tap(menu)
        tap(app.buttons["Off"])
        var positions = try await receipt()
        for _ in 0..<30 where positions.mediaRevisions != [0, 1, 2, 3] {
            try await Task.sleep(for: .milliseconds(300))
            positions = try await receipt()
        }
        XCTAssertEqual(positions.mediaRevisions, [0, 1, 2, 3])
        XCTAssertEqual(Array(positions.openedFiles.dropFirst(before.openedFiles.count)), ["fixture-file"])
        XCTAssertEqual(positions.replans.map(\.index), [3, 5, nil])
        XCTAssertEqual(positions.subtitleRequests, [3, 5])
        XCTAssertEqual(positions.replans.map(\.position), positions.replans.map(\.position).sorted())
        XCTAssertGreaterThan(positions.replans.first?.position ?? 0, 82)
        XCTAssertFalse(app.staticTexts["French extracted cue"].exists)
        tap(app.buttons["silo.playback.close"])
        for _ in 0..<30 {
            let stopped = try await receipt()
            if let sourcePosition = stopped.position {
                XCTAssertGreaterThanOrEqual(sourcePosition, positions.replans.last?.position ?? .infinity)
                XCTAssertEqual(stopped.mediaRevisions, [0, 1, 2, 3])
                return
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTFail("The Silo session should stop at its original source position.")
    }

    private struct EmbeddedSubtitleReceipt: Decodable {
        struct Replan: Decodable {
            let index: Int?
            let position: Double
        }

        let openedFiles: [String]
        let replans: [Replan]
        let mediaRevisions: [Int]
        let subtitleRequests: [Int]
        let position: Double?
    }

    private struct RemoteSubtitleReceipt: Decodable {
        let remoteFixture: Bool
        let remoteSearches: Int
        let remoteDownloads: Int
        let remoteListings: Int
        let remoteReplans: Int
        let remoteReplanPosition: Double?
        let mediaRequests: Int
        let replannedMediaRequests: Int
        let startFiles: [String]
        let subtitleRequests: [String]
    }

    private struct SubtitleReceipt: Decodable {
        let subtitleFixture: Bool
        let mediaRequests: Int
        let replannedMediaRequests: Int
        let subtitleRequests: [String]
        let rejectedSubtitleRequests: Int
        let startFiles: [String]
    }

    private struct Receipt: Decodable {
        let mediaRequests: Int
        let replannedMediaRequests: Int
        let qualityCap: Int?
        let replanPosition: Double?
        let position: Double?
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        element.tap()
    }

    @MainActor
    private func type(_ value: String, into field: XCUIElement) {
        tap(field)
        field.typeText(value)
    }
}
#endif
