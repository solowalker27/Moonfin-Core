import SwiftUI
import XCTest
@testable import MoonfinNative

final class PlaybackKeyboardShortcutTests: XCTestCase {
    // lib/playback/player_key_bindings.dart
    func testOriginalKeyboardAliasesResolveWithoutConsumingSystemShortcuts() {
        XCTAssertEqual(PlaybackKeyboardAction.action(for: .space), .togglePlayback)
        XCTAssertEqual(PlaybackKeyboardAction.action(for: "k"), .togglePlayback)
        XCTAssertEqual(PlaybackKeyboardAction.action(for: .leftArrow), .seekBack)
        XCTAssertEqual(PlaybackKeyboardAction.action(for: "j"), .seekBack)
        XCTAssertEqual(PlaybackKeyboardAction.action(for: .rightArrow), .seekForward)
        XCTAssertEqual(PlaybackKeyboardAction.action(for: "l"), .seekForward)
        XCTAssertEqual(PlaybackKeyboardAction.action(for: "H", modifiers: .shift), .close)
        XCTAssertEqual(PlaybackKeyboardAction.action(for: .escape), .close)
        XCTAssertEqual(PlaybackKeyboardAction.action(for: "i"), .information)
        XCTAssertNil(PlaybackKeyboardAction.action(for: "i", modifiers: .shift))
        XCTAssertNil(PlaybackKeyboardAction.action(for: "i", modifiers: .command))
        XCTAssertNil(PlaybackKeyboardAction.action(for: .leftArrow, modifiers: .control))
        XCTAssertNil(PlaybackKeyboardAction.action(for: "f"))
    }

    func testQueueAndRepeatedKeysUseTheOriginalTimingRules() {
        XCTAssertEqual(PlaybackKeyboardAction.action(for: "N", modifiers: .shift), .next)
        XCTAssertEqual(PlaybackKeyboardAction.action(for: "P", modifiers: .shift), .previous)
        XCTAssertNil(PlaybackKeyboardAction.action(for: "n"))
        XCTAssertEqual(PlaybackKeyboardAction.action(for: .space, modifiers: .shift), .togglePlayback)
        XCTAssertTrue(PlaybackKeyboardAction.seekBack.acceptsRepeat)
        XCTAssertTrue(PlaybackKeyboardAction.seekForward.acceptsRepeat)
        XCTAssertFalse(PlaybackKeyboardAction.close.acceptsRepeat)
        XCTAssertFalse(PlaybackKeyboardAction.next.acceptsRepeat)
    }

    func testLocalOptionsDoNotCompeteWithGroupTransport() {
        XCTAssertFalse(PlaybackKeyboardAction.togglePlayback.allowedInGroup)
        XCTAssertFalse(PlaybackKeyboardAction.seekForward.allowedInGroup)
        XCTAssertFalse(PlaybackKeyboardAction.skipSegment.allowedInGroup)
        XCTAssertFalse(PlaybackKeyboardAction.faster.allowedInGroup)
        XCTAssertTrue(PlaybackKeyboardAction.information.allowedInGroup)
        XCTAssertTrue(PlaybackKeyboardAction.mute.allowedInGroup)
        XCTAssertTrue(PlaybackKeyboardAction.subtitles.allowedInGroup)
        XCTAssertTrue(PlaybackKeyboardAction.close.allowedInGroup)
    }
}
