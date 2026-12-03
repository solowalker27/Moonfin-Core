import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseIncompleteRecordingsTests: XCTestCase {
    let jellyfinID = "2aa52be63a4348379ae542c659ca0555"
    let jellyfinDashes = "2AA52BE6-3A43-4837-9AE5-42C659CA0555"
    let anotherID = "d8257e14644b4c649c3f7cba40e2ef72"

    func testGuestAndUnadvertisedPluginNeverLoadRecordingState() async throws {
        let off = Fixture(jellyfinID, supported: false)
        let unavailable = try await client(.jellyfin, off).load(recordingIDs: [jellyfinID])
        XCTAssertNil(unavailable.status(for: jellyfinID))
        let offPaths = await off.paths
        XCTAssertEqual(offPaths, ["/prefix/Moonfin/Ping"])

        let missing = Fixture(jellyfinID)
        let empty = try await client(.jellyfin, missing).load(recordingIDs: ["", "not-a-jellyfin-id"])
        XCTAssertNil(empty.status(for: jellyfinID))
        let missingPaths = await missing.paths
        XCTAssertEqual(missingPaths, [])
    }

    func testOnlyAdoptsRequestedVisibleRecordingIDsAndDecodesFlutterStatus() async throws {
        let fixture = Fixture(jellyfinID, otherID: anotherID)
        let view = try await client(.jellyfin, fixture).load(recordingIDs: [jellyfinDashes, jellyfinID])
        let status = try XCTUnwrap(view.status(for: jellyfinDashes))
        XCTAssertNil(view.status(for: anotherID))
        XCTAssertEqual(status.id, jellyfinID)
        XCTAssertEqual(status.recordedMinutes, 23)
        XCTAssertEqual(status.expectedMinutes, 37)
        XCTAssertEqual(status.completeShowing, .scheduled)
        XCTAssertEqual(status.scheduledStart?.ISO8601Format(), "2027-01-18T22:00:00Z")
        XCTAssertEqual(status.channelName, "Fixture Channel")
        XCTAssertTrue(view.canManage)

        let requests = await fixture.requests
        let scoped = try XCTUnwrap(requests.first { $0.url?.path.hasSuffix("/Incomplete") == true })
        let query = try XCTUnwrap(URLComponents(url: try XCTUnwrap(scoped.url), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query, [URLQueryItem(name: "itemIds", value: jellyfinID)])
    }

    func testBadgesAreAllowedWithoutManagingAndPermissionsDenialClearsThem() async throws {
        let viewer = Fixture("41", canManage: false)
        let visible = try await client(.emby, viewer).load(recordingIDs: ["41"])
        XCTAssertNotNil(visible.status(for: "41"))
        XCTAssertFalse(visible.canManage)
        await assertRefused {
            try await self.client(.emby, viewer).keepAsComplete("41", from: visible)
        }
        let requests = await viewer.requests
        XCTAssertFalse(requests.contains { $0.httpMethod == "POST" })

        let restricted = Fixture("41", canRead: false)
        let denied = try await client(.emby, restricted).load(recordingIDs: ["41"])
        XCTAssertNil(denied.status(for: "41"))
    }

    func testKeepAsCompleteRevalidatesTheExactAuthorizedItemAndUsesProviderAuth() async throws {
        for (kind, id): (ServerKind, String) in [(.jellyfin, jellyfinID), (.emby, "41")] {
            let fixture = Fixture(id)
            let client = client(kind, fixture)
            let visible = try await client.load(recordingIDs: [id])
            try await client.keepAsComplete(id, from: visible)
            let requests = await fixture.requests
            let post = try XCTUnwrap(requests.last)
            XCTAssertEqual(post.url?.path, "/prefix/Moonfin/LiveTv/Recordings/\(id)/Dismiss")
            XCTAssertEqual(post.httpMethod, "POST")
            XCTAssertTrue(post.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)
            XCTAssertEqual(requests.filter { $0.url?.path.hasSuffix("/Incomplete") == true }.count, 2)
            let updated = try await client.load(recordingIDs: [id])
            XCTAssertNil(updated.status(for: id))
        }
    }

    func testRejectsUnseenForeignAndStaleRecordingsBeforeMutation() async throws {
        let fixture = Fixture(jellyfinID, otherID: anotherID)
        let owner = client(.jellyfin, fixture)
        let snapshot = try await owner.load(recordingIDs: [jellyfinID])
        await assertRefused { try await owner.keepAsComplete(self.anotherID, from: snapshot) }
        await assertRefused {
            try await self.client(.jellyfin, fixture, user: "profile-two").keepAsComplete(self.jellyfinID, from: snapshot)
        }
        await fixture.dropRecording()
        await assertRefused { try await owner.keepAsComplete(self.jellyfinID, from: snapshot) }
        let requests = await fixture.requests
        XCTAssertFalse(requests.contains { $0.httpMethod == "POST" })
    }

    private func client(_ kind: ServerKind, _ fixture: Fixture, user: String = "viewer") -> MoonbaseIncompleteRecordingsClient {
        let session = ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!, serverName: "Fixture",
                                    kind: kind, userID: user, userName: "Viewer", token: "synthetic", deviceID: "fixture")
        return MoonbaseIncompleteRecordingsClient(session: session) { try await fixture.send($0) }
    }

    private func assertRefused(_ action: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await action()
            XCTFail("The recording must be scoped to the current authorized profile.", file: file, line: line)
        } catch {}
    }

    private actor Fixture {
        let id: String
        let otherID: String?
        let supported: Bool
        let canManage: Bool
        let canRead: Bool
        private var present = true
        private(set) var requests: [URLRequest] = []
        var paths: [String] { requests.compactMap { $0.url?.path } }

        init(_ id: String, otherID: String? = nil, supported: Bool = true, canManage: Bool = true, canRead: Bool = true) {
            self.id = id
            self.otherID = otherID
            self.supported = supported
            self.canManage = canManage
            self.canRead = canRead
        }

        func dropRecording() { present = false }

        func send(_ request: URLRequest) throws -> Data {
            requests.append(request)
            switch request.url?.path {
            case "/prefix/Moonfin/Ping":
                return try JSONSerialization.data(withJSONObject: ["incompleteRecordingsSupported": supported])
            case "/prefix/Users/Me", "/prefix/Users/viewer":
                return try JSONSerialization.data(withJSONObject: [
                    "Id": "viewer", "Policy": ["EnableLiveTvAccess": canRead, "EnableLiveTvManagement": canManage]
                ])
            case "/prefix/Moonfin/LiveTv/Recordings/Incomplete":
                guard canRead else { throw MediaServerError.http(403) }
                let ids = [present ? id : nil, otherID].compactMap { $0 }
                return try JSONSerialization.data(withJSONObject: ids.map { id in
                    ["itemId": id, "recordedMinutes": 22.8, "expectedMinutes": "37", "state": "scheduled",
                     "scheduledStart": "2027-01-18T22:00:00Z", "channelName": "Fixture Channel"]
                })
            case "/prefix/Moonfin/LiveTv/Recordings/\(id)/Dismiss":
                present = false
                return Data()
            default:
                throw MediaServerError.http(404)
            }
        }
    }
}
