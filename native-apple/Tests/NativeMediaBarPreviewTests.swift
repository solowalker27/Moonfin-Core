import XCTest
@testable import MoonfinNative

final class NativeMediaBarPreviewTests: XCTestCase {
    func testPreviewAndAudioAreOffByDefaultAndStoredPerProfile() {
        let old = Data(#"{"profiles":{"viewer":"gallery","other":"moonfin"}}"#.utf8)
        var preferences = NativeMediaBarPreferences(data: old)
        XCTAssertEqual(preferences.preview(for: "viewer"), .init(enabled: false, playsAudio: false))
        preferences.setPreview(.init(enabled: true, playsAudio: false), for: "viewer")
        preferences.setPreview(.init(enabled: false, playsAudio: true), for: "other")
        let loaded = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(loaded.preview(for: "viewer"), .init(enabled: true, playsAudio: false))
        XCTAssertEqual(loaded.preview(for: "other"), .init(enabled: false, playsAudio: true))
        XCTAssertEqual(loaded.preview(for: "foreign"), .init(enabled: false, playsAudio: false))
        XCTAssertEqual(loaded.mode(for: "viewer"), .gallery)
    }

    func testMobileAndTVRespectFlutterLayoutEligibility() {
        let mobile = NativeMediaBarMode.allCases.filter { NativeMediaBarPreviewPolicy.supports($0, mobile: true) }
        let television = NativeMediaBarMode.allCases.filter { NativeMediaBarPreviewPolicy.supports($0, mobile: false) }
        XCTAssertEqual(mobile, [.moonfin, .gallery, .banner])
        XCTAssertEqual(television, [.moonfin, .makd, .gallery, .banner, .aya])
    }

    func testVisibleHomeContextRejectsDisappearanceBackgroundAndAccessibleAutoplay() {
        var policy = NativeMediaBarPreviewPolicy(visible: true, browsingHome: true, foreground: true,
                                                interactionPaused: false, reduceMotion: false, assistiveNavigation: false)
        XCTAssertTrue(policy.allowsPreview)
        for key in [\NativeMediaBarPreviewPolicy.visible, \.browsingHome, \.foreground] {
            policy[keyPath: key] = false
            XCTAssertFalse(policy.allowsPreview)
            policy[keyPath: key] = true
        }
        for key in [\NativeMediaBarPreviewPolicy.interactionPaused, \.reduceMotion, \.assistiveNavigation] {
            policy[keyPath: key] = true
            XCTAssertFalse(policy.allowsPreview)
            policy[keyPath: key] = false
        }
    }

    func testRevealArmsThreeSecondsAfterSelectionAndPreparationIsBounded() {
        XCTAssertEqual(NativeMediaBarPreviewPolicy.settleDelay, .milliseconds(500))
        XCTAssertEqual(NativeMediaBarPreviewPolicy.maxPreparation, .seconds(20))
        XCTAssertEqual(NativeMediaBarPreviewPolicy.waitBeforeReveal(elapsed: .milliseconds(500)), .milliseconds(2500))
        XCTAssertEqual(NativeMediaBarPreviewPolicy.waitBeforeReveal(elapsed: .seconds(4)), .zero)
    }

    func testTrailerCanNegotiateOnlyAsTheAuthorizedTrailerItem() throws {
        let session = ServerSession(baseURL: URL(string: "https://media.example")!, serverName: "Fixture", kind: .jellyfin,
                                    userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "test")
        let title = MediaItem(id: "film", name: "Film", type: "Movie")
        let invalid = MediaItem(id: "", name: "Invalid", type: "Trailer")
        let audio = MediaItem(id: "audio", name: "Audio Only", type: "Audio")
        let trailer = MediaItem(id: "trailer", name: "Film Trailer", type: "Trailer", runtimeTicks: 100_000_000)
        let request = try XCTUnwrap(NativeMediaBarPreviewRequest.make(title: title, localTrailers: [invalid, title, audio, trailer],
                                                                    session: session))
        XCTAssertEqual(request.itemID, "trailer")
        XCTAssertEqual(request.userID, "viewer")
        XCTAssertEqual(request.accountID, session.accountID)
        XCTAssertEqual(request.serverURL, session.baseURL)
        XCTAssertEqual(request.resumeTicks, 0)
        XCTAssertFalse(request.usesJellyfinEDL)
        XCTAssertFalse(request.supportsMediaSegments)
        XCTAssertNil(NativeMediaBarPreviewRequest.make(title: title, localTrailers: [invalid, title, audio], session: session))
    }
}
