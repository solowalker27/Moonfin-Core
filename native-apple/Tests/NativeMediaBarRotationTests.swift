import XCTest
@testable import MoonfinNative

final class NativeMediaBarRotationTests: XCTestCase {
    func testExistingProfileKeepsItsModeAndGetsFlutterDefaultsAndIntervals() {
        let old = Data(#"{"profiles":{"viewer":"gallery"}}"#.utf8)
        var preferences = NativeMediaBarPreferences(data: old)
        XCTAssertEqual(preferences.mode(for: "viewer"), .gallery)
        XCTAssertTrue(preferences.rotation(for: "viewer").autoAdvance)
        XCTAssertEqual(preferences.rotation(for: "viewer").interval, .tenSeconds)
        XCTAssertEqual(NativeMediaBarRotation.Interval.allCases.map(\.rawValue), [5, 10, 15, 30])

        preferences.setRotation(.init(autoAdvance: false, interval: .thirtySeconds), for: "viewer")
        let reopened = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(reopened.mode(for: "viewer"), .gallery)
        XCTAssertFalse(reopened.rotation(for: "viewer").autoAdvance)
        XCTAssertEqual(reopened.rotation(for: "viewer").interval, .thirtySeconds)
        XCTAssertTrue(reopened.rotation(for: "another-user").autoAdvance)
        XCTAssertEqual(reopened.rotation(for: "another-user").interval, .tenSeconds)
    }

    func testManualDirectionsPreserveSelectedIdentityAndOnlyNextWraps() {
        let first = movie("first")
        let second = movie("second")
        let third = movie("third")
        var state = FeaturedMediaBarSelection()
        XCTAssertFalse(state.move(.previous, in: [first, second, third], mode: .moonfin))
        XCTAssertTrue(state.move(.next, in: [first, second, third], mode: .moonfin))
        XCTAssertEqual(state.active(in: [first, second, third])?.id, "second")
        XCTAssertEqual(state.active(in: [third, second, first])?.id, "second")
        XCTAssertTrue(state.move(.previous, in: [third, second, first], mode: .aya))
        XCTAssertEqual(state.active(in: [third, second, first])?.id, "third")
        XCTAssertFalse(state.move(.next, in: [third, first], mode: .off))
        state.select("third", from: [first, second, third])
        XCTAssertTrue(state.move(.next, in: [first, second, third], mode: .bookshelf))
        XCTAssertEqual(state.active(in: [first, second, third])?.id, "first")
        XCTAssertFalse(state.move(.next, in: [first], mode: .banner))
    }

    func testAutomaticBookshelfStopsAtTheEndWhileGalleryWraps() {
        let titles = [movie("a"), movie("b")]
        var state = FeaturedMediaBarSelection()
        XCTAssertTrue(state.move(.automatic, in: titles, mode: .bookshelf))
        XCTAssertFalse(state.move(.automatic, in: titles, mode: .bookshelf))
        XCTAssertEqual(state.active(in: titles)?.id, "b")
        XCTAssertTrue(state.move(.automatic, in: titles, mode: .gallery))
        XCTAssertEqual(state.active(in: titles)?.id, "a")
        XCTAssertFalse(state.move(.automatic, in: [MediaItem](), mode: .gallery))
    }

    func testRotationPausesOffscreenOffRouteAndDuringAccessibleInteraction() {
        var context = FeaturedMediaBarRotationAvailability(visible: true, browsingHome: true,
            foreground: true, interactionPaused: false, reduceMotion: false, assistiveNavigation: false)
        XCTAssertTrue(context.allowsAutomaticAdvance)
        for key in [\FeaturedMediaBarRotationAvailability.visible, \.browsingHome, \.foreground] {
            context[keyPath: key] = false
            XCTAssertFalse(context.allowsAutomaticAdvance)
            context[keyPath: key] = true
        }
        for key in [\FeaturedMediaBarRotationAvailability.interactionPaused, \.reduceMotion, \.assistiveNavigation] {
            context[keyPath: key] = true
            XCTAssertFalse(context.allowsAutomaticAdvance)
            context[keyPath: key] = false
        }
    }

    private func movie(_ id: String) -> MediaItem { MediaItem(id: id, name: id, type: "Movie") }
}
