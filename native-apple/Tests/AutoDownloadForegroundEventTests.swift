#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class AutoDownloadForegroundEventTests: XCTestCase {
    // test/offline/auto_download_service_test.dart:444–477 and
    // lib/data/services/auto_download_service.dart:313–339.
    func testOnlyLibraryAdditionsAndTheOpenedUsersChangesCoalesceAtThirtySeconds() async {
        let wait = ControlledWait()
        let events = AutoDownloadEventDebouncer(wait: wait.pause)
        let owner = session("viewer")
        let other = session("someone-else")
        var checked: [String] = []
        events.configure(session: owner, canCheck: { $0 == owner }, perform: { checked.append($0.accountID) })

        events.receive(frame(#"{"MessageType":"LibraryChanged","Data":{"ItemsUpdated":["one"],"ItemsRemoved":["two"]}}"#), from: owner)
        events.receive(frame(#"{"MessageType":"UserDataChanged","Data":{"UserId":"someone-else","UserDataList":[{"ItemId":"one"}]}}"#), from: owner)
        events.receive(frame(#"{"MessageType":"Play","Data":{"ItemIds":["one"]}}"#), from: owner)
        events.receive(frame(#"{"MessageType":"LibraryChanged","Data":{"ItemsAdded":["one"]}}"#), from: other)
        events.receive(frame("malformed"), from: owner)
        await Task.yield()
        XCTAssertTrue(wait.sleeps.isEmpty)

        events.receive(frame(#"{"MessageType":"LibraryChanged","Data":{"ItemsAdded":["one"]}}"#), from: owner)
        await waitUntil { wait.sleeps.count == 1 }
        events.receive(frame(#"{"MessageType":"LibraryChanged","Data":{"ItemsAdded":["two"]}}"#), from: owner)
        await waitUntil { wait.sleeps.count == 2 }
        events.receive(frame(#"{"MessageType":"UserDataChanged","Data":{"UserId":"viewer","UserDataList":[{"ItemId":"one"}]}}"#), from: owner)
        await waitUntil { wait.sleeps.count == 3 }
        XCTAssertEqual(wait.sleeps, [.seconds(30), .seconds(30), .seconds(30)])
        wait.release(0)
        wait.release(1)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertTrue(checked.isEmpty)
        wait.release(2)
        await waitUntil { checked.count == 1 }
        XCTAssertEqual(checked, [owner.accountID])
    }

    func testPlaybackStopSupersedesTheSocketDelayAndKeepsTheShortCheckThroughAnEventBurst() async {
        let wait = ControlledWait()
        let events = AutoDownloadEventDebouncer(wait: wait.pause)
        let owner = session("viewer")
        var checked: [String] = []
        events.configure(session: owner, canCheck: { $0 == owner }, perform: { checked.append($0.accountID) })
        let own = frame(#"{"MessageType":"UserDataChanged","Data":{"UserId":"viewer","UserDataList":[{"ItemId":"episode"}]}}"#)
        events.receive(own, from: owner)
        await waitUntil { wait.sleeps.count == 1 }
        events.playbackStopped(for: owner)
        await waitUntil { wait.sleeps.count == 2 }
        events.receive(own, from: owner)
        events.playbackStopped(for: owner)
        for _ in 0..<8 { await Task.yield() }
        XCTAssertEqual(wait.sleeps, [.seconds(30), .seconds(3)])
        wait.release(0)
        for _ in 0..<8 { await Task.yield() }
        XCTAssertTrue(checked.isEmpty)
        wait.release(1)
        await waitUntil { checked.count == 1 }
        XCTAssertEqual(checked, [owner.accountID])
    }

    func testReadyChangeReplacesTheSocketDelayWithoutDisplacingAnEarlierPlaybackStop() async {
        let wait = ControlledWait()
        let events = AutoDownloadEventDebouncer(wait: wait.pause)
        let owner = session("viewer")
        var checks = 0
        events.configure(session: owner, canCheck: { $0 == owner }, perform: { _ in checks += 1 })
        let own = frame(#"{"MessageType":"UserDataChanged","Data":{"UserId":"viewer","UserDataList":[{"ItemId":"episode"}]}}"#)
        events.receive(own, from: owner)
        await waitUntil { wait.sleeps.count == 1 }
        events.readyChanged(for: owner)
        await waitUntil { wait.sleeps.count == 2 }
        wait.release(0)
        wait.release(1)
        await waitUntil { checks == 1 }
        XCTAssertEqual(wait.sleeps, [.seconds(30), .seconds(3)])

        events.playbackStopped(for: owner)
        await waitUntil { wait.sleeps.count == 3 }
        events.readyChanged(for: owner)
        for _ in 0..<8 { await Task.yield() }
        XCTAssertEqual(wait.sleeps, [.seconds(30), .seconds(3), .seconds(3)])
        wait.release(2)
        await waitUntil { checks == 2 }
    }

    func testPausedSignedOutAndNetworkDeniedTimersCannotUseTheOldProfile() async {
        let wait = ControlledWait()
        let events = AutoDownloadEventDebouncer(wait: wait.pause)
        let owner = session("viewer")
        let replacement = session("replacement")
        let message = frame(#"{"MessageType":"LibraryChanged","Data":{"ItemsAdded":["new"]}}"#)
        var connected = true
        var checked: [String] = []
        func configure(_ session: ServerSession?) {
            events.configure(session: session, canCheck: { $0 == session && connected },
                             perform: { checked.append($0.accountID) })
        }

        configure(owner)
        events.receive(message, from: owner)
        await waitUntil { wait.sleeps.count == 1 }
        configure(nil)
        wait.release(0)
        for _ in 0..<5 { await Task.yield() }
        events.receive(message, from: owner)
        XCTAssertTrue(checked.isEmpty)

        configure(owner)
        events.receive(message, from: owner)
        await waitUntil { wait.sleeps.count == 2 }
        configure(replacement)
        wait.release(1)
        events.receive(message, from: owner)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(wait.sleeps.count, 2)
        XCTAssertTrue(checked.isEmpty)

        events.receive(message, from: replacement)
        await waitUntil { wait.sleeps.count == 3 }
        connected = false
        wait.release(2)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertTrue(checked.isEmpty)
        events.receive(message, from: replacement)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(wait.sleeps.count, 3)

        connected = true
        events.receive(message, from: replacement)
        await waitUntil { wait.sleeps.count == 4 }
        wait.release(3)
        await waitUntil { checked.count == 1 }
        XCTAssertEqual(checked, [replacement.accountID])
    }

    func testRemovingTheScopeCancelsACheckAlreadyAwaitingItsServer() async {
        let wait = ControlledWait()
        let events = AutoDownloadEventDebouncer(wait: wait.pause)
        let owner = session("viewer")
        var release: CheckedContinuation<Void, Never>?
        var ended = false
        events.configure(session: owner, canCheck: { _ in true }, perform: { _ in
            await withCheckedContinuation { release = $0 }
            XCTAssertTrue(Task.isCancelled)
            ended = true
        })
        events.receive(frame(#"{"MessageType":"UserDataChanged","Data":{"UserId":"viewer"}}"#), from: owner)
        await waitUntil { wait.sleeps.count == 1 }
        wait.release(0)
        await waitUntil { release != nil }
        events.configure(session: nil, canCheck: { _ in false }, perform: { _ in XCTFail("Closed profile") })
        release?.resume()
        await waitUntil { ended }
    }

    private func frame(_ json: String) -> Data { Data(json.utf8) }

    private func session(_ user: String) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://example.test")!, serverName: "Fixture", kind: .jellyfin,
                      userID: user, userName: user, token: "stub", deviceID: "device")
    }

    private func waitUntil(_ predicate: () -> Bool, line: UInt = #line) async {
        for _ in 0..<100 where !predicate() { try? await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(predicate(), line: line)
    }

    @MainActor private final class ControlledWait {
        private(set) var sleeps: [Duration] = []
        private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]

        func pause(_ duration: Duration) async throws {
            let index = sleeps.count
            sleeps.append(duration)
            await withCheckedContinuation { waiting[index] = $0 }
        }

        func release(_ index: Int) {
            waiting.removeValue(forKey: index)?.resume()
        }
    }
}
#endif
