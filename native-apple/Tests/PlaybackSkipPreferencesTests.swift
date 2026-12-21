import Foundation
import UIKit
import XCTest
@testable import MoonfinNative

final class PlaybackSkipPreferencesTests: XCTestCase {
    // lib/ui/screens/settings/panel/video_playback_screen.dart
    func testRangesAndDefaultsMatchTheFlutterPlaybackSettings() throws {
        XCTAssertEqual(PlaybackSkipInterval.allCases.map(\.rawValue), [1, 3, 5, 10, 15, 30, 45, 60])
        for interval in PlaybackSkipInterval.allCases {
            XCTAssertNotNil(UIImage(systemName: interval.symbol(for: .backward)))
            XCTAssertNotNil(UIImage(systemName: interval.symbol(for: .forward)))
        }

        let name = "PlaybackSkipDefaults-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = PlaybackSkipPreferences(store: defaults)
        XCTAssertEqual(preferences.offset(for: .backward), -10)
        XCTAssertEqual(preferences.offset(for: .forward), 30)
        defaults.set(33, forKey: PlaybackSkipPreferences.backwardKey)
        XCTAssertEqual(PlaybackSkipPreferences(store: defaults).offset(for: .backward), -10)
        defaults.set(8_000, forKey: PlaybackSkipPreferences.forwardKey)
        XCTAssertEqual(PlaybackSkipPreferences(store: defaults).offset(for: .forward), 30)
    }

    func testConfiguredOffsetsRoundTripAndRemainDirectionalUntilPlayback() throws {
        let name = "PlaybackSkipCustom-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = PlaybackSkipPreferences(store: defaults)
        preferences.backward = .fortyFive
        preferences.forward = .three
        let restored = PlaybackSkipPreferences(store: defaults)
        XCTAssertEqual(restored.offset(for: .backward), -45)
        XCTAssertEqual(restored.offset(for: .forward), 3)

        let rewind = Data(#"{"MessageType":"Playstate","Data":{"Command":"Rewind"}}"#.utf8)
        let forward = Data(#"{"MessageType":"Playstate","Data":{"Command":"FastForward"}}"#.utf8)
        let absolute = Data(#"{"MessageType":"Playstate","Data":{"Command":"Seek","SeekPositionTicks":50000000}}"#.utf8)
        XCTAssertEqual(RemoteReceiverEvent.decode(rewind), .transport(.skip(.backward)))
        XCTAssertEqual(RemoteReceiverEvent.decode(forward), .transport(.skip(.forward)))
        XCTAssertEqual(RemoteReceiverEvent.decode(absolute), .transport(.seek(50_000_000)))
    }

    @MainActor
    func testConfiguredSkipsUseTheOriginalMediaClockAndStillHonorEdits() async throws {
        let name = "PlaybackSkipEDL-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = PlaybackSkipPreferences(store: defaults)
        preferences.backward = .five
        preferences.forward = .three

        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4")
            ?? Bundle(for: Self.self).url(forResource: "Demo", withExtension: "mp4"))
        let request = PlaybackRequest(
            title: "Demo", itemID: "demo", serverURL: nil, userID: "", authorization: "", accessToken: "",
            usesJellyfinEDL: false, runtimeTicks: 160_000_000, localURL: media
        )
        var activityCount = 0
        let session = NativePlayerSession(request: request, onActivity: { activityCount += 1 },
                                          startsPaused: true, editLoader: { _, _ in
            try EdlPlaybackPolicy.parse("5 7 0")
        })
        defer { session.stop() }
        await session.start()
        await session.seekFromNavigation(to: 2.5)
        let activityBeforeSkip = activityCount
        await session.seekRelative(by: preferences.offset(for: .forward), reportsActivity: false)
        XCTAssertEqual(session.navigationPosition, 7, accuracy: 0.15)
        XCTAssertEqual(activityCount, activityBeforeSkip)
        await session.seekRelative(by: preferences.offset(for: .backward))
        XCTAssertEqual(session.navigationPosition, 2, accuracy: 0.15)
        XCTAssertEqual(activityCount, activityBeforeSkip + 1)
    }
}
