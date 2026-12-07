#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadActivityTests: XCTestCase {
    private let itemID = "017b72e2f83f465b91ac194baeacd07a"
    private let alternateID = "78c4405a748f4ee68fd585e64d57cac61"
    private let bookmark: Int64 = 9_007_199_254_740_993

    // lib/data/services/download_service.dart:2666–2713,3036–3081.
    func testConvertedRequestUsesItsExactSessionAndIsolatesDashboardFromRealPlayback() async throws {
        let owner = session("viewer")
        let fixture = Fixture(owner: owner, ticks: bookmark)
        let original = try MediaServer(session: owner).downloadRequest(for: itemID, mediaSourceID: alternateID, quality: .mobile360p)
        let activity = try XCTUnwrap(fixture.reporter.begin(request: original, accountID: owner.accountID,
            itemID: itemID, title: "Fixture Movie", type: "Movie", runtimeTicks: nil, quality: .mobile360p,
            policy: .init(wifiOnly: true, availability: .available)))

        let input = try query(original)
        let converted = try query(activity.request)
        XCTAssertEqual(input["PlaySessionId"], converted["PlaySessionId"])
        XCTAssertEqual(converted["MediaSourceId"], alternateID)
        XCTAssertNotEqual(converted["DeviceId"], owner.deviceID)
        let deviceID = try XCTUnwrap(converted["DeviceId"])
        XCTAssertTrue(activity.request.value(forHTTPHeaderField: "Authorization")?.contains("DeviceId=\"\(deviceID)\"") == true)
        XCTAssertFalse(activity.request.allowsCellularAccess)

        activity.receivedMedia()
        await until { fixture.waits.count == 1 }
        XCTAssertEqual(fixture.waits, [.seconds(10)])
        fixture.releaseWait()
        await until { fixture.waits.count == 2 }
        activity.finish()
        activity.finish()
        await until { fixture.events.count == 3 }
        fixture.releaseWait()
        XCTAssertEqual(fixture.events.map { $0.url?.lastPathComponent }, ["Playing", "Progress", "Stopped"])
        for request in fixture.events {
            let payload = try body(request)
            XCTAssertEqual(payload["PlaySessionId"] as? String, input["PlaySessionId"])
            XCTAssertEqual(payload["MediaSourceId"] as? String, alternateID)
            XCTAssertEqual((payload["PositionTicks"] as? NSNumber)?.int64Value, bookmark)
            XCTAssertNil(payload["ItemId"], "An item-bound check-in changes Jellyfin's user data")
            XCTAssertFalse(request.allowsCellularAccess)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("DeviceId=\"\(deviceID)\"") == true)
        }
        for request in fixture.events.prefix(2) {
            let payload = try body(request)
            XCTAssertEqual(payload["PlayMethod"] as? String, "Transcode")
            XCTAssertEqual((payload["Item"] as? [String: Any])?["Id"] as? String, itemID)
        }
        XCTAssertNil(try body(fixture.events[2])["Item"])
        XCTAssertNil(try body(fixture.events[2])["Failed"], "A normal dashboard stop should not signal a server failure")
    }

    func testOptOutOriginalDifferentOwnerForgedURLAndClosedScopeDoNotReport() async throws {
        let owner = session("viewer")
        let actual = try MediaServer(session: owner).downloadRequest(for: itemID, quality: .mobile360p)
        let fixture = Fixture(owner: owner, ticks: 0)
        let reporter = fixture.reporter
        let policy = DownloadNetworkPolicy(wifiOnly: false, availability: .unknown)
        func begin(_ request: URLRequest, _ owner: ServerSession, _ quality: OfflineDownloadQuality) -> DownloadActivity.Run? {
            reporter.begin(request: request, accountID: owner.accountID, itemID: itemID, title: "Fixture",
                           type: "Movie", runtimeTicks: nil, quality: quality, policy: policy)
        }

        fixture.enabled = false
        XCTAssertNil(begin(actual, owner, .mobile360p))
        fixture.enabled = true
        XCTAssertNil(begin(actual, owner, .original))
        XCTAssertNil(begin(actual, session("foreign"), .mobile360p))
        var foreign = actual
        foreign.url = URL(string: "https://different.example/Videos/\(itemID)/stream.mp4?Static=false&PlaySessionId=known")
        XCTAssertNil(begin(foreign, owner, .mobile360p))
        var wrongAuthority = actual
        wrongAuthority.setValue("MediaBrowser Token=\"unrelated\"", forHTTPHeaderField: "Authorization")
        XCTAssertNil(begin(wrongAuthority, owner, .mobile360p))

        let running = try XCTUnwrap(begin(actual, owner, .mobile360p))
        running.receivedMedia()
        await until { fixture.waits.count == 1 }
        fixture.owner = nil
        fixture.releaseWait()
        running.finish()
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(fixture.events.map { $0.url?.lastPathComponent }, ["Playing"])
        XCTAssertNil(begin(actual, owner, .mobile360p))
        XCTAssertEqual(fixture.bookmarkReads, 1)
    }

    func testStartFailureStillStopsOnceAndAnUnknownResumeDoesNotInventATick() async throws {
        let owner = session("viewer")
        let fixture = Fixture(owner: owner, ticks: nil)
        fixture.failStart = true
        let request = try MediaServer(session: owner).downloadRequest(for: itemID, quality: .mobile360p)
        let running = try XCTUnwrap(fixture.reporter.begin(request: request, accountID: owner.accountID,
            itemID: itemID, title: "Fixture", type: "Episode", runtimeTicks: 80_000_001, quality: .mobile360p,
            policy: .init(wifiOnly: false, availability: .unknown)))
        running.finish(hasMedia: true)
        running.finish(hasMedia: true)
        await until { fixture.events.count == 2 }
        XCTAssertEqual(fixture.events.map { $0.url?.lastPathComponent }, ["Playing", "Stopped"])
        XCTAssertTrue(fixture.waits.isEmpty)
        XCTAssertTrue(try fixture.events.allSatisfy { try body($0)["PositionTicks"] == nil })
        let start = try body(fixture.events[0])
        XCTAssertEqual((start["Item"] as? [String: Any])?["Type"] as? String, "Episode")
        XCTAssertEqual(((start["Item"] as? [String: Any])?["RunTimeTicks"] as? NSNumber)?.int64Value, 80_000_001)
    }

    func testRefusedRequestBeforeMediaNeverAnnouncesOnTheServer() async throws {
        let owner = session("viewer")
        let fixture = Fixture(owner: owner, ticks: 0)
        let request = try MediaServer(session: owner).downloadRequest(for: itemID, quality: .mobile360p)
        let running = try XCTUnwrap(fixture.reporter.begin(request: request, accountID: owner.accountID,
            itemID: itemID, title: "Fixture", type: "Episode", runtimeTicks: nil, quality: .mobile360p,
            policy: .init(wifiOnly: false, availability: .unknown)))
        running.finish()
        running.receivedMedia()
        for _ in 0..<30 { await Task.yield() }
        XCTAssertTrue(fixture.events.isEmpty)
        XCTAssertEqual(fixture.bookmarkReads, 0)
    }

    private func session(_ id: String) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://fixture.example/jellyfin")!, serverName: "Fixture",
                      kind: .jellyfin, userID: id, userName: id, token: "fixture-token", deviceID: "fixture-device")
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let fields = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: fields.compactMap { field in field.value.map { (field.name, $0) } })
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<160 where !condition() { await Task.yield() }
        XCTAssertTrue(condition())
    }

    @MainActor
    private final class Fixture {
        var owner: ServerSession?
        var enabled = true
        var events: [URLRequest] = []
        var waits: [Duration] = []
        var bookmarkReads = 0
        var failStart = false
        let ticks: Int64?
        private var released: CheckedContinuation<Void, Never>?

        lazy var reporter = DownloadActivity(enabled: { [unowned self] in enabled },
            activeSession: { [unowned self] in owner },
            bookmark: { [unowned self] _, _, _ in bookmarkReads += 1; return ticks },
            wait: { [unowned self] duration in
                waits.append(duration)
                await withCheckedContinuation { released = $0 }
            },
            send: { [unowned self] request in
                events.append(request)
                if failStart && request.url?.lastPathComponent == "Playing" { throw URLError(.timedOut) }
            })

        init(owner: ServerSession, ticks: Int64?) {
            self.owner = owner
            self.ticks = ticks
        }

        func releaseWait() {
            let current = released
            released = nil
            current?.resume()
        }
    }
}
#endif
