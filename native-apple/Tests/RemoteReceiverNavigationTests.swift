import Foundation
import XCTest
@testable import MoonfinNative

final class RemoteReceiverNavigationTests: XCTestCase {
    // test/auth/session_remote_command_test.dart translates app navigation and remote search.
    func testReceivesHomeDirectionsAndSearchEditsThroughGeneralCommand() throws {
        XCTAssertEqual(try event("GoHome"), .navigation(.home))
        XCTAssertEqual(try event("MoveUp"), .navigation(.move(.up)))
        XCTAssertEqual(try event("MoveDown"), .navigation(.move(.down)))
        XCTAssertEqual(try event("MoveLeft"), .navigation(.move(.left)))
        XCTAssertEqual(try event("MoveRight"), .navigation(.move(.right)))
        XCTAssertEqual(try event("Select"), .navigation(.select))
        XCTAssertEqual(try event("Back"), .navigation(.back))
        XCTAssertEqual(try event("GoToSearch", ["MoonfinInputId": "phone"]), .navigation(.search(inputID: "phone")))
        XCTAssertEqual(try event("SendString", ["String": "", "MoonfinInputId": "phone", "MoonfinRevision": "2"]),
                       .navigation(.text(.init(value: "", inputID: "phone", revision: 2))))
        XCTAssertNil(try event("SendString", ["MoonfinInputId": "phone", "MoonfinRevision": "2"]))
        XCTAssertNil(try event("SendString", ["String": "stale", "MoonfinInputId": "phone", "MoonfinRevision": "-1"]))
    }

    func testSearchPreservesLatestInputAcrossOutOfOrderPhoneEditsAndAllowsClearing() {
        var search = RemoteSearchInput(inputID: "new")
        XCTAssertTrue(search.accept(.init(value: "film", inputID: "new", revision: 3)))
        XCTAssertFalse(search.accept(.init(value: "stale", inputID: "new", revision: 2)))
        XCTAssertFalse(search.accept(.init(value: "wrong phone", inputID: "old", revision: 8)))
        XCTAssertEqual(search.text, "film")
        XCTAssertTrue(search.accept(.init(value: "", inputID: "new", revision: 4)))
        XCTAssertEqual(search.text, "")
        XCTAssertTrue(search.accept(.init(value: "other controller", inputID: nil, revision: nil)))
        XCTAssertEqual(search.text, "other controller")
    }

    func testDirectionalMovementKeepsTheNearestFocusInTheRequestedDirection() {
        let targets = [
            RemoteCatalogFocusTarget(id: "top-left", frame: CGRect(x: 0, y: 0, width: 40, height: 60)),
            RemoteCatalogFocusTarget(id: "top-right", frame: CGRect(x: 60, y: 0, width: 40, height: 60)),
            RemoteCatalogFocusTarget(id: "bottom-left", frame: CGRect(x: 0, y: 85, width: 40, height: 60)),
            RemoteCatalogFocusTarget(id: "bottom-right", frame: CGRect(x: 60, y: 85, width: 40, height: 60)),
        ]
        XCTAssertEqual(RemoteCatalogFocusTarget.next(after: nil, moving: .down, among: targets), "top-left")
        XCTAssertEqual(RemoteCatalogFocusTarget.next(after: "top-left", moving: .right, among: targets), "top-right")
        XCTAssertEqual(RemoteCatalogFocusTarget.next(after: "top-right", moving: .down, among: targets), "bottom-right")
        XCTAssertEqual(RemoteCatalogFocusTarget.next(after: "bottom-right", moving: .left, among: targets), "bottom-left")
        XCTAssertEqual(RemoteCatalogFocusTarget.next(after: "bottom-right", moving: .down, among: targets), "bottom-right")
    }

    // Flutter treats 1 as 1%, only positive values below 1 as fractions, and clamps other finite values.
    func testParsesSenderPercentagesAndRejectsInvalidVolumes() throws {
        let cases: [(String, Float)] = [("0", 0), ("1", 0.01), ("25", 0.25), ("100", 1), ("-1", 0), ("101", 1), ("0.5", 0.5)]
        for (raw, expected) in cases {
            XCTAssertEqual(try event("SetVolume", ["Volume": raw]), .volume(.set(expected)))
        }
        for raw in ["", "oops", "25garbage", "NaN", "Infinity", "-Infinity"] {
            XCTAssertNil(try event("SetVolume", ["Volume": raw]))
        }
        XCTAssertEqual(try event("SetVolume", ["Volume": 25]), .volume(.set(0.25)))
        XCTAssertNil(try event("SetVolume", ["Volume": true]))
        XCTAssertEqual(try event("VolumeUp"), .volume(.step(1)))
        XCTAssertEqual(try event("VolumeDown"), .volume(.step(-1)))
        XCTAssertEqual(try event("Mute"), .volume(.mute(true)))
        XCTAssertEqual(try event("Unmute"), .volume(.mute(false)))
        XCTAssertEqual(try event("ToggleMute"), .volume(.toggleMute))
    }

    @MainActor
    func testConsecutiveRemoteStepsAndMuteActOnlyOnTheNativePlayer() {
        let request = PlaybackRequest(title: "Remote fixture", itemID: "item", serverURL: nil,
                                      userID: "", authorization: "", accessToken: "", usesJellyfinEDL: false)
        let session = NativePlayerSession(request: request)
        session.applyRemoteVolume(.set(0.4))
        session.applyRemoteVolume(.step(1))
        session.applyRemoteVolume(.step(1))
        XCTAssertEqual(session.player.volume, 0.6, accuracy: 0.001)
        session.applyRemoteVolume(.mute(true))
        session.applyRemoteVolume(.mute(true))
        XCTAssertTrue(session.player.isMuted)
        XCTAssertEqual(session.player.volume, 0.6, accuracy: 0.001)
        session.changePlaybackVolume(by: -0.2)
        session.applyRemoteVolume(.mute(false))
        XCTAssertFalse(session.player.isMuted)
        XCTAssertEqual(session.player.volume, 0.4, accuracy: 0.001)

        session.applyRemoteVolume(.set(0))
        session.applyRemoteVolume(.toggleMute)
        XCTAssertFalse(session.player.isMuted)
        XCTAssertEqual(session.player.volume, 0.4, accuracy: 0.001)
    }

    private func event(_ name: String, _ args: [String: Any]? = nil) throws -> RemoteReceiverEvent? {
        var fields: [String: Any] = ["Name": name]
        if let args { fields["Arguments"] = args }
        let data = try JSONSerialization.data(withJSONObject: ["MessageType": "GeneralCommand", "Data": fields])
        return RemoteReceiverEvent.decode(data)
    }
}
